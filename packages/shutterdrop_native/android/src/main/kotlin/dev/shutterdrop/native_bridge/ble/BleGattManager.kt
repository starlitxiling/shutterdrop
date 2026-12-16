package dev.shutterdrop.native_bridge.ble

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattDescriptor
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import androidx.core.content.ContextCompat
import java.util.IdentityHashMap
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.atomic.AtomicBoolean

@SuppressLint("MissingPermission")
class BleGattManager(
    private val context: Context,
    private val emitEvent: (Map<String, Any?>) -> Unit,
) {
    private sealed class GattOp {
        abstract val charUuid: String

        class RequestMtu(
            val mtu: Int,
            val onComplete: (Boolean) -> Unit,
        ) : GattOp() {
            override val charUuid: String = ""
        }

        class EnableSubscription(
            override val charUuid: String,
            val characteristic: BluetoothGattCharacteristic,
            val enableValue: ByteArray,
            val onComplete: (Boolean) -> Unit,
            var retryCount: Int = 0,
        ) : GattOp()

        class ReadCharacteristic(
            override val charUuid: String,
            val characteristic: BluetoothGattCharacteristic,
            val onComplete: (ByteArray?) -> Unit,
        ) : GattOp()

        class WriteCharacteristic(
            override val charUuid: String,
            val characteristic: BluetoothGattCharacteristic,
            val bytes: ByteArray,
            val onComplete: ((Boolean) -> Unit)? = null,
        ) : GattOp()
    }

    private class ClosingGattEntry(
        val gatt: BluetoothGatt,
        val timeoutRunnable: Runnable,
        val callbacks: MutableList<() -> Unit>,
    )

    private val bluetoothManager =
        context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
    private val adapter: BluetoothAdapter? get() = bluetoothManager?.adapter
    private val locationManager =
        context.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val gattLock = Any()
    private val scanLock = Any()
    private val classicLock = Any()

    private val discovered = ConcurrentHashMap<String, BluetoothDevice>()
    private val characteristics = ConcurrentHashMap<String, BluetoothGattCharacteristic>()
    private val gattOpQueue = ArrayDeque<GattOp>()
    private val closingGatts = IdentityHashMap<BluetoothGatt, ClosingGattEntry>()
    private val scanStartTimestampsMs = ArrayDeque<Long>()

    private var activeGatt: BluetoothGatt? = null
    private var connectCallback: ((Boolean) -> Unit)? = null
    private var connectInProgress = false
    private var activeConnectRequiredServiceUuid: String? = null
    private var activeConnectDeepSleepWakePulse = false
    private var deepSleepPulseConnected = false
    private var deepSleepPulseRunnable: Runnable? = null
    private var inFlightOp: GattOp? = null
    private var pendingOpTimeout: Runnable? = null
    private var pendingCccdRetryRunnable: Runnable? = null
    private var isScanning = false
    private var pendingDelayedScanRunnable: Runnable? = null

    @Volatile
    private var gpsEnabled = false

    @Volatile
    private var activeScanServiceUuid: String? = null

    private var classicPairReceiver: BroadcastReceiver? = null
    private var classicPairTimeout: Runnable? = null
    private var classicPairCallback: ((Boolean) -> Unit)? = null
    private var classicPairDone: AtomicBoolean? = null
    private var bondingClassicAddress: String? = null

    private val scanCallback = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            val device = result.device ?: return
            val address = device.address ?: return
            val deviceName = if (hasBleConnectPermission()) {
                try {
                    device.name
                } catch (_: SecurityException) {
                    null
                }
            } else {
                null
            }
            val scanRecord = result.scanRecord
            val rawName = deviceName?.takeIf { it.isNotBlank() }
                ?: scanRecord?.deviceName?.takeIf { it.isNotBlank() }
            val nikonMfgBytes = scanRecord?.getManufacturerSpecificData(NIKON_MANUFACTURER_ID)
            val sonyMfgBytes = scanRecord?.getManufacturerSpecificData(SONY_MANUFACTURER_ID)
            val isSonyCameraMfg = isSonyCameraManufacturerData(sonyMfgBytes)
            val canonMfgBytes = scanRecord?.getManufacturerSpecificData(CANON_MANUFACTURER_ID)
            val matchedCompanyId: Int?
            val matchedMfgBytes: ByteArray?
            val mfgFallbackCameraName: String?
            when {
                nikonMfgBytes != null -> {
                    matchedCompanyId = NIKON_MANUFACTURER_ID
                    matchedMfgBytes = nikonMfgBytes
                    mfgFallbackCameraName = "Nikon Camera"
                }
                isSonyCameraMfg && sonyMfgBytes != null -> {
                    matchedCompanyId = SONY_MANUFACTURER_ID
                    matchedMfgBytes = sonyMfgBytes
                    mfgFallbackCameraName = "Sony Camera"
                }
                canonMfgBytes != null -> {
                    matchedCompanyId = CANON_MANUFACTURER_ID
                    matchedMfgBytes = canonMfgBytes
                    mfgFallbackCameraName = "Canon Camera"
                }
                else -> {
                    matchedCompanyId = null
                    matchedMfgBytes = null
                    mfgFallbackCameraName = null
                }
            }
            val advertisedServiceUuids = scanRecord?.serviceUuids
                ?.map { it.uuid.toString() }
                .orEmpty()
            val serviceFallbackCameraName =
                fallbackCameraNameForServiceUuids(advertisedServiceUuids)
            val fallbackCameraName = mfgFallbackCameraName ?: serviceFallbackCameraName
            val hasCameraMfgData = matchedCompanyId != null
            val requestedService = activeScanServiceUuid
            val matchesRequestedService = requestedService.isNullOrBlank() ||
                advertisedServiceUuids.any {
                    it.equals(requestedService, ignoreCase = true)
                }
            val isCamera = hasCameraMfgData ||
                serviceFallbackCameraName != null ||
                isCameraDeviceName(rawName) ||
                (!requestedService.isNullOrBlank() && matchesRequestedService)

            val displayName = rawName ?: fallbackCameraName ?: return
            if (!requestedService.isNullOrBlank() && !matchesRequestedService && !isCamera) {
                return
            }

            var isBonded = isDeviceBonded(device)
            if (isCamera && !isBonded && rawName != null && hasClassicCameraBond(rawName, null)) {
                isBonded = true
            }
            discovered[address] = device
            discovered[address.uppercase()] = device
            val payload = mutableMapOf<String, Any?>(
                "type" to "ble_device_found",
                "deviceId" to address,
                "name" to displayName,
                "rssi" to result.rssi,
                "bonded" to isBonded,
                "isCamera" to isCamera,
                "fromLiveScan" to true,
            )
            if (matchedCompanyId != null && matchedMfgBytes != null) {
                payload["manufacturerCompanyId"] = matchedCompanyId
                payload["manufacturerData"] = matchedMfgBytes.map { it.toInt() and 0xFF }
            }
            emitEvent(payload)
        }

        override fun onScanFailed(errorCode: Int) {
            synchronized(scanLock) {
                isScanning = false
            }
            emitBleError(
                status = errorCode,
                operation = "bleStartScan",
                detail = "BLE LE scanner reported ${describeScanError(errorCode)}",
            )
        }
    }

    private val gattCallback = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
            val isClosing = synchronized(gattLock) { closingGatts.containsKey(gatt) }
            if (isClosing) {
                if (newState == BluetoothProfile.STATE_DISCONNECTED || status != BluetoothGatt.GATT_SUCCESS) {
                    finishGracefulClose(gatt)
                }
                return
            }

            val isActiveOrPending = synchronized(gattLock) {
                if (activeGatt === gatt) {
                    true
                } else if (activeGatt == null && connectInProgress && connectCallback != null) {
                    activeGatt = gatt
                    true
                } else {
                    false
                }
            }
            if (!isActiveOrPending) {
                if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                    closeGattSafely(gatt)
                }
                return
            }

            if (newState == BluetoothProfile.STATE_CONNECTED && status == BluetoothGatt.GATT_SUCCESS) {
                val isDeepSleepPulse: Boolean
                synchronized(gattLock) {
                    activeGatt = gatt
                    connectInProgress = true
                    isDeepSleepPulse = activeConnectDeepSleepWakePulse
                    if (isDeepSleepPulse) {
                        deepSleepPulseConnected = true
                    }
                }
                if (isDeepSleepPulse) {
                    scheduleDeepSleepWakePulseDisconnect(gatt)
                } else {
                    startDiscoverServicesOrDisconnect(gatt)
                }
            } else if (newState == BluetoothProfile.STATE_DISCONNECTED || status != BluetoothGatt.GATT_SUCCESS) {
                val completedPulseCallback: ((Boolean) -> Unit)?
                synchronized(gattLock) {
                    if (activeGatt === gatt && activeConnectDeepSleepWakePulse && deepSleepPulseConnected) {
                        cancelDeepSleepPulseRunnableLocked()
                        activeGatt = null
                        characteristics.clear()
                        connectInProgress = false
                        activeConnectDeepSleepWakePulse = false
                        deepSleepPulseConnected = false
                        activeConnectRequiredServiceUuid = null
                        completedPulseCallback = connectCallback
                        connectCallback = null
                    } else {
                        completedPulseCallback = null
                    }
                }
                if (completedPulseCallback != null) {
                    emitGattLog(
                        "INFO",
                        "",
                        ByteArray(0),
                        "Deep-sleep wake pulse link released (status=$status)",
                    )
                    closeGattSafely(gatt)
                    completedPulseCallback.invoke(true)
                    return
                }
                if (status != BluetoothGatt.GATT_SUCCESS) {
                    emitBleError(
                        status = status,
                        operation = "connectGatt",
                        detail = "newState=$newState",
                    )
                }
                closeGattSafely(gatt)
                handleDisconnected(gatt)
            }
        }

        override fun onMtuChanged(gatt: BluetoothGatt, mtu: Int, status: Int) {
            val finishedMtuOp: GattOp.RequestMtu?
            synchronized(gattLock) {
                val currentOp = inFlightOp
                if (currentOp is GattOp.RequestMtu) {
                    inFlightOp = null
                    cancelOpTimeoutLocked()
                    finishedMtuOp = currentOp
                } else {
                    finishedMtuOp = null
                }
            }
            emitGattLog("INFO", "", ByteArray(0), "MTU changed to $mtu (${describeGattStatus(status)})")
            finishedMtuOp?.onComplete?.invoke(status == BluetoothGatt.GATT_SUCCESS)
            if (finishedMtuOp != null) {
                drainGattOpQueue()
            }
        }

        override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
            val callback: ((Boolean) -> Unit)?
            val succeeded = status == BluetoothGatt.GATT_SUCCESS
            var serviceSummary = ""
            var requiredServiceMissing: String? = null
            synchronized(gattLock) {
                if (activeGatt !== gatt) {
                    return
                }
                connectInProgress = false
                if (succeeded) {
                    characteristics.clear()
                    val serviceParts = ArrayList<String>()
                    val discoveredServiceCharCounts = HashMap<String, Int>()
                    for (service in gatt.services) {
                        val lowerServiceUuid = service.uuid.toString().lowercase()
                        val charShorts = ArrayList<String>()
                        for (ch in service.characteristics) {
                            val lowerUuid = ch.uuid.toString().lowercase()
                            characteristics[lowerUuid] = ch
                            charShorts.add(shortUuid(lowerUuid))
                        }
                        discoveredServiceCharCounts[lowerServiceUuid] = service.characteristics.size
                        serviceParts.add("${shortUuid(lowerServiceUuid)}[${charShorts.joinToString(",")}]")
                    }
                    serviceSummary = serviceParts.joinToString(" ")
                    val requiredService = activeConnectRequiredServiceUuid
                    if (!hasRequiredService(requiredService, discoveredServiceCharCounts)) {
                        requiredServiceMissing = requiredService
                    }
                }
                callback = connectCallback
                connectCallback = null
                activeConnectRequiredServiceUuid = null
            }
            if (succeeded && requiredServiceMissing == null) {
                emitGattLog(
                    "INFO",
                    "",
                    ByteArray(0),
                    "Discovered ${gatt.services.size} services / ${characteristics.size} chars: $serviceSummary",
                )
                // Always request MTU >= 185 on all Android versions (including Android 14/15)
                // so 41-byte Nikon 00002007 GEO writes are never truncated by default ATT_MTU=23.
                synchronized(gattLock) {
                    if (activeGatt === gatt) {
                        gattOpQueue.addFirst(GattOp.RequestMtu(mtu = PREFERRED_MTU, onComplete = {}))
                    }
                }
            } else {
                val missingUuid = requiredServiceMissing
                if (missingUuid != null) {
                    val refreshed = refreshGattCache(gatt)
                    emitBleError(
                        status = GATT_REQUIRED_SERVICE_MISSING_STATUS,
                        operation = "discoverServices",
                        uuid = missingUuid,
                        detail = "Required service $missingUuid not found ($serviceSummary; cacheRefreshed=$refreshed)",
                    )
                } else {
                    emitBleError(status = status, operation = "discoverServices")
                }
                val cancelledOps: List<GattOp>
                synchronized(gattLock) {
                    if (activeGatt === gatt) {
                        activeGatt = null
                        characteristics.clear()
                    }
                    cancelledOps = drainPendingOpsLocked()
                }
                gracefulDisconnectAndClose(gatt) {
                    callback?.invoke(false)
                }
                failOps(cancelledOps)
                return
            }
            callback?.invoke(true)
            drainGattOpQueue()
        }

        override fun onDescriptorWrite(
            gatt: BluetoothGatt,
            descriptor: BluetoothGattDescriptor,
            status: Int,
        ) {
            val ok = status == BluetoothGatt.GATT_SUCCESS
            val charUuid = descriptor.characteristic?.uuid?.toString() ?: ""
            var retryOp: GattOp.EnableSubscription? = null
            val finished: GattOp.EnableSubscription?
            synchronized(gattLock) {
                val current = inFlightOp
                if (current is GattOp.EnableSubscription) {
                    if (!ok && activeGatt === gatt && shouldRetryCccdStatus(status, current.retryCount)) {
                        current.retryCount += 1
                        cancelOpTimeoutLocked()
                        retryOp = current
                        finished = null
                    } else {
                        finished = current
                        inFlightOp = null
                        cancelOpTimeoutLocked()
                    }
                } else {
                    finished = null
                }
            }
            val opToRetry = retryOp
            if (opToRetry != null) {
                emitGattLog(
                    "INFO",
                    charUuid,
                    opToRetry.enableValue,
                    "CCCD write returned ${describeGattStatus(status)}; retrying (${opToRetry.retryCount}/$MAX_CCCD_INTERNAL_ERROR_RETRIES) in ${CCCD_RETRY_DELAY_MS}ms",
                )
                val retryRunnable = Runnable {
                    val shouldDispatch: Boolean
                    synchronized(gattLock) {
                        pendingCccdRetryRunnable = null
                        shouldDispatch = activeGatt === gatt && inFlightOp === opToRetry
                        if (shouldDispatch) {
                            scheduleOpTimeoutLocked(opToRetry)
                        }
                    }
                    if (!shouldDispatch) return@Runnable
                    val started = writeCccdDescriptor(gatt, opToRetry.characteristic, opToRetry.enableValue)
                    if (!started) {
                        val ownedByUs = synchronized(gattLock) {
                            if (inFlightOp === opToRetry) {
                                inFlightOp = null
                                cancelOpTimeoutLocked()
                                true
                            } else {
                                false
                            }
                        }
                        if (ownedByUs) {
                            emitBleError(
                                status = status,
                                operation = "writeCccd",
                                uuid = charUuid,
                                detail = "retry ${opToRetry.retryCount}/$MAX_CCCD_INTERNAL_ERROR_RETRIES dispatch failed",
                            )
                            opToRetry.onComplete(false)
                            drainGattOpQueue()
                        }
                    }
                }
                synchronized(gattLock) {
                    cancelPendingCccdRetryLocked()
                    pendingCccdRetryRunnable = retryRunnable
                }
                mainHandler.postDelayed(retryRunnable, CCCD_RETRY_DELAY_MS)
                return
            }
            if (ok) {
                emitGattLog(
                    "TX",
                    charUuid,
                    finished?.enableValue ?: ByteArray(0),
                    "CCCD enabled (${describeGattStatus(status)})",
                )
            } else {
                emitBleError(status = status, operation = "writeCccd", uuid = charUuid)
            }
            finished?.onComplete?.invoke(ok)
            drainGattOpQueue()
        }

        override fun onCharacteristicWrite(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            status: Int,
        ) {
            val ok = status == BluetoothGatt.GATT_SUCCESS
            val finished: GattOp.WriteCharacteristic?
            synchronized(gattLock) {
                val current = inFlightOp
                if (current is GattOp.WriteCharacteristic) {
                    finished = current
                    inFlightOp = null
                    cancelOpTimeoutLocked()
                } else {
                    finished = null
                }
            }
            finished?.let {
                if (ok) {
                    emitGattLog("TX", it.charUuid, it.bytes, "Write completed (${describeGattStatus(status)})")
                } else {
                    emitBleError(
                        status = status,
                        operation = "writeCharacteristic",
                        uuid = it.charUuid,
                    )
                }
                it.onComplete?.invoke(ok)
            }
            drainGattOpQueue()
        }

        override fun onCharacteristicRead(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            value: ByteArray,
            status: Int,
        ) {
            val resolved = if (status == BluetoothGatt.GATT_SUCCESS) value else null
            handleCharacteristicRead(characteristic, resolved, status)
        }

        @Deprecated("Deprecated in API 33")
        override fun onCharacteristicRead(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            status: Int,
        ) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) return
            @Suppress("DEPRECATION")
            val resolved = if (status == BluetoothGatt.GATT_SUCCESS) characteristic.value else null
            handleCharacteristicRead(characteristic, resolved, status)
        }

        override fun onCharacteristicChanged(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            value: ByteArray,
        ) {
            handleCharacteristicChanged(characteristic, value)
        }

        @Deprecated("Deprecated in API 33")
        override fun onCharacteristicChanged(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
        ) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) return
            @Suppress("DEPRECATION")
            val value = characteristic.value ?: ByteArray(0)
            handleCharacteristicChanged(characteristic, value)
        }
    }

    private val locationListener = object : LocationListener {
        override fun onLocationChanged(location: Location) {
            if (!gpsEnabled) return
            emitEvent(
                mapOf(
                    "type" to "location_update",
                    "latitude" to location.latitude,
                    "longitude" to location.longitude,
                    "altitudeMeters" to location.altitude,
                    "timestampMs" to location.time,
                ),
            )
        }
    }

    fun hasBleScanPermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.BLUETOOTH_SCAN,
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.ACCESS_FINE_LOCATION,
            ) == PackageManager.PERMISSION_GRANTED
        }
    }

    fun hasBleConnectPermission(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.BLUETOOTH_CONNECT,
            ) == PackageManager.PERMISSION_GRANTED
        } else {
            true
        }
    }

    fun hasLocationPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.ACCESS_FINE_LOCATION,
        ) == PackageManager.PERMISSION_GRANTED ||
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.ACCESS_COARSE_LOCATION,
            ) == PackageManager.PERMISSION_GRANTED
    }

    fun startScan(serviceUuid: String? = null) {
        if (!hasBleScanPermission()) {
            emitBleError(
                status = -1,
                operation = "bleStartScan",
                detail = "缺少蓝牙扫描权限（附近设备 / 定位）",
            )
            return
        }
        val btAdapter = adapter
        if (btAdapter == null || !isAdapterEnabled(btAdapter)) {
            emitBleError(
                status = -1,
                operation = "bleStartScan",
                detail = "手机蓝牙未开启",
            )
            return
        }
        activeScanServiceUuid = serviceUuid?.trim()?.takeIf { it.isNotEmpty() }

        // Surface already-connected GATT and already-paired (bonded) camera devices
        // tagged with fromLiveScan=false before live advertisements arrive.
        emitKnownDevices(activeScanServiceUuid)

        val scanner = try {
            btAdapter.bluetoothLeScanner
        } catch (_: SecurityException) {
            null
        } catch (_: Exception) {
            null
        }
        if (scanner == null) {
            emitBleError(
                status = -1,
                operation = "bleStartScan",
                detail = "系统 BLE 扫描器不可用（请确认蓝牙已开启）",
            )
            return
        }

        val delayMs: Long
        synchronized(scanLock) {
            pendingDelayedScanRunnable?.let { mainHandler.removeCallbacks(it) }
            pendingDelayedScanRunnable = null
            if (isScanning) {
                try {
                    scanner.stopScan(scanCallback)
                } catch (_: SecurityException) {
                } catch (_: Exception) {
                }
                isScanning = false
            }
            val nowMs = SystemClock.elapsedRealtime()
            pruneScanTimestampsLocked(nowMs)
            delayMs = computeScanThrottleDelayMs(scanStartTimestampsMs.toList(), nowMs)
            if (delayMs == 0L) {
                startLeScanLocked(scanner, nowMs)
                return
            }
        }

        val boundedDelayMs = delayMs.coerceAtMost(MAX_SCAN_THROTTLE_WAIT_MS)
        emitGattLog(
            "INFO",
            "",
            ByteArray(0),
            "BLE scan throttled (${boundedDelayMs}ms) to respect Android 5-scans/30s quota",
        )
        val delayedRunnable = Runnable {
            val activeScanner = try {
                adapter?.bluetoothLeScanner
            } catch (_: SecurityException) {
                null
            } catch (_: Exception) {
                null
            } ?: return@Runnable
            synchronized(scanLock) {
                if (pendingDelayedScanRunnable == null) return@Runnable
                pendingDelayedScanRunnable = null
                val nowMs = SystemClock.elapsedRealtime()
                pruneScanTimestampsLocked(nowMs)
                startLeScanLocked(activeScanner, nowMs)
            }
        }
        synchronized(scanLock) {
            pendingDelayedScanRunnable = delayedRunnable
        }
        mainHandler.postDelayed(delayedRunnable, boundedDelayMs)
    }

    private fun isAdapterEnabled(btAdapter: BluetoothAdapter): Boolean {
        return try {
            btAdapter.isEnabled
        } catch (_: SecurityException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    private fun pruneScanTimestampsLocked(nowMs: Long) {
        while (scanStartTimestampsMs.isNotEmpty() &&
            nowMs - scanStartTimestampsMs.first() >= SCAN_THROTTLE_WINDOW_MS
        ) {
            scanStartTimestampsMs.removeFirst()
        }
    }

    private fun startLeScanLocked(
        scanner: android.bluetooth.le.BluetoothLeScanner,
        nowMs: Long,
    ) {
        val settings = ScanSettings.Builder()
            .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
            .build()
        try {
            // Use unfiltered scan so Nikon 0x0399 / Sony 0x012D / Canon 0x01A9
            // manufacturer advertisements and camera-named peripherals are never dropped.
            scanner.startScan(emptyList(), settings, scanCallback)
            scanStartTimestampsMs.addLast(nowMs)
            isScanning = true
        } catch (e: SecurityException) {
            isScanning = false
            emitBleError(
                status = -1,
                operation = "bleStartScan",
                detail = "BLE scan permission error: ${e.message ?: "SecurityException"}",
            )
        } catch (e: Exception) {
            isScanning = false
            emitBleError(
                status = -1,
                operation = "bleStartScan",
                detail = "BLE scan start failed: ${e.message ?: e.javaClass.simpleName}",
            )
        }
    }

    private fun emitKnownDevices(requestedServiceUuid: String?) {
        if (!hasBleConnectPermission()) return
        val seenAddresses = HashSet<String>()
        val candidates = ArrayList<BluetoothDevice>()

        val connectedGatt = try {
            bluetoothManager?.getConnectedDevices(BluetoothProfile.GATT).orEmpty()
        } catch (_: SecurityException) {
            emptyList()
        } catch (_: Exception) {
            emptyList()
        }
        for (device in connectedGatt) {
            val addr = device.address?.uppercase() ?: continue
            if (seenAddresses.add(addr)) {
                candidates.add(device)
            }
        }

        val bonded = try {
            adapter?.bondedDevices.orEmpty()
        } catch (_: SecurityException) {
            emptySet()
        } catch (_: Exception) {
            emptySet()
        }
        for (device in bonded) {
            val addr = device.address?.uppercase() ?: continue
            if (seenAddresses.add(addr)) {
                candidates.add(device)
            }
        }

        for (device in candidates) {
            val address = device.address ?: continue
            val name = try {
                device.name?.trim()
            } catch (_: SecurityException) {
                null
            } ?: continue
            if (name.isEmpty()) continue

            val isCamera = isCameraDeviceName(name)
            val deviceType = try {
                device.type
            } catch (_: SecurityException) {
                BluetoothDevice.DEVICE_TYPE_UNKNOWN
            }
            if (!isCamera && deviceType == BluetoothDevice.DEVICE_TYPE_CLASSIC) {
                continue
            }
            if (!requestedServiceUuid.isNullOrBlank() && !isCamera) {
                continue
            }

            discovered[address] = device
            discovered[address.uppercase()] = device
            emitEvent(
                mapOf(
                    "type" to "ble_device_found",
                    "deviceId" to address,
                    "name" to name,
                    "rssi" to -50,
                    "bonded" to isDeviceBonded(device),
                    "isCamera" to isCamera,
                    "fromLiveScan" to false,
                ),
            )
        }
    }

    private fun isDeviceBonded(device: BluetoothDevice): Boolean {
        if (!hasBleConnectPermission()) return false
        return try {
            device.bondState == BluetoothDevice.BOND_BONDED
        } catch (_: SecurityException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    fun stopScan() {
        val shouldStop: Boolean
        synchronized(scanLock) {
            pendingDelayedScanRunnable?.let { mainHandler.removeCallbacks(it) }
            pendingDelayedScanRunnable = null
            shouldStop = isScanning
            isScanning = false
        }
        if (!shouldStop || !hasBleScanPermission()) return
        try {
            adapter?.bluetoothLeScanner?.stopScan(scanCallback)
        } catch (_: SecurityException) {
        } catch (_: Exception) {
        }
    }

    fun connect(
        deviceId: String,
        requiredServiceUuid: String? = null,
        deepSleepWakePulse: Boolean = false,
        onResult: (Boolean) -> Unit,
    ) {
        if (!hasBleConnectPermission()) {
            emitBleError(
                status = -1,
                operation = "connectGatt",
                detail = "缺少蓝牙连接权限",
            )
            onResult(false)
            return
        }
        val btAdapter = adapter
        if (btAdapter == null || !isAdapterEnabled(btAdapter)) {
            emitBleError(
                status = -1,
                operation = "connectGatt",
                detail = "手机蓝牙未开启",
            )
            onResult(false)
            return
        }
        val normalizedId = deviceId.trim()
        if (normalizedId.isEmpty()) {
            onResult(false)
            return
        }
        val device = discovered[normalizedId]
            ?: discovered[normalizedId.uppercase()]
            ?: try {
                btAdapter.getRemoteDevice(normalizedId.uppercase())
            } catch (_: IllegalArgumentException) {
                null
            } catch (_: SecurityException) {
                null
            }

        if (device == null) {
            onResult(false)
            return
        }

        val previousGatt: BluetoothGatt?
        val previousConnectCallback: ((Boolean) -> Unit)?
        val cancelledOps: List<GattOp>
        synchronized(gattLock) {
            cancelDeepSleepPulseRunnableLocked()
            previousGatt = activeGatt
            activeGatt = null
            characteristics.clear()
            connectInProgress = true
            activeConnectRequiredServiceUuid =
                if (deepSleepWakePulse) null else requiredServiceUuid?.trim()?.lowercase()?.takeIf { it.isNotEmpty() }
            activeConnectDeepSleepWakePulse = deepSleepWakePulse
            deepSleepPulseConnected = false
            previousConnectCallback = connectCallback
            connectCallback = onResult
            cancelledOps = drainPendingOpsLocked()
        }
        previousConnectCallback?.invoke(false)
        failOps(cancelledOps)
        previousGatt?.let {
            gracefulDisconnectAndClose(it)
        }

        val gatt = try {
            device.connectGatt(context, false, gattCallback, BluetoothDevice.TRANSPORT_LE)
        } catch (_: SecurityException) {
            null
        } catch (_: Exception) {
            null
        }

        if (gatt == null) {
            val failedCallback: ((Boolean) -> Unit)?
            synchronized(gattLock) {
                failedCallback = if (connectCallback === onResult) {
                    connectCallback = null
                    connectInProgress = false
                    activeConnectRequiredServiceUuid = null
                    activeConnectDeepSleepWakePulse = false
                    deepSleepPulseConnected = false
                    onResult
                } else {
                    null
                }
            }
            failedCallback?.invoke(false)
        } else {
            synchronized(gattLock) {
                if (activeGatt == null && connectCallback === onResult) {
                    activeGatt = gatt
                }
            }
        }
    }

    fun isGattConnected(): Boolean = synchronized(gattLock) { activeGatt != null }

    fun disconnect(onComplete: (() -> Unit)? = null) {
        setGpsSyncEnabled(false)
        cleanupClassicPairing()
        val gattToClose: BluetoothGatt?
        val pendingConnect: ((Boolean) -> Unit)?
        val cancelledOps: List<GattOp>
        synchronized(gattLock) {
            cancelDeepSleepPulseRunnableLocked()
            gattToClose = activeGatt
            activeGatt = null
            characteristics.clear()
            connectInProgress = false
            activeConnectRequiredServiceUuid = null
            activeConnectDeepSleepWakePulse = false
            deepSleepPulseConnected = false
            pendingConnect = connectCallback
            connectCallback = null
            cancelledOps = drainPendingOpsLocked()
        }
        pendingConnect?.invoke(false)
        failOps(cancelledOps)
        if (gattToClose != null) {
            gracefulDisconnectAndClose(gattToClose, onComplete)
        } else {
            onComplete?.invoke()
        }
    }

    fun createBond(deviceId: String): Boolean {
        if (!hasBleConnectPermission()) return false
        val normalizedId = deviceId.trim()
        if (normalizedId.isEmpty()) return false
        synchronized(gattLock) {
            // Never call createBond() concurrently with connectGatt/discoverServices or in-flight GATT ops.
            if (connectInProgress || inFlightOp != null) {
                return false
            }
        }
        val device = discovered[normalizedId]
            ?: discovered[normalizedId.uppercase()]
            ?: try {
                adapter?.getRemoteDevice(normalizedId.uppercase())
            } catch (_: IllegalArgumentException) {
                null
            } catch (_: SecurityException) {
                null
            }
            ?: return false

        return try {
            when (device.bondState) {
                BluetoothDevice.BOND_BONDED,
                BluetoothDevice.BOND_BONDING -> true
                BluetoothDevice.BOND_NONE -> device.createBond()
                else -> false
            }
        } catch (_: SecurityException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    fun hasClassicCameraBond(
        cameraName: String,
        serverDeviceName: String?,
        fallbackName: String? = null,
    ): Boolean {
        if (!hasBleConnectPermission()) return false
        val btAdapter = adapter ?: return false
        val localAdapterName = try {
            btAdapter.name?.trim()?.takeIf { it.isNotEmpty() }
        } catch (_: SecurityException) {
            null
        } catch (_: Exception) {
            null
        }
        return findBondedClassicDevice(
            btAdapter = btAdapter,
            localAdapterName = localAdapterName,
            cameraName,
            serverDeviceName,
            fallbackName,
        ) != null
    }

    private fun findBondedClassicDevice(
        btAdapter: BluetoothAdapter,
        localAdapterName: String?,
        vararg candidateTargets: String?,
    ): BluetoothDevice? {
        val targets = candidateTargets
            .mapNotNull { it?.trim() }
            .filter { it.isNotEmpty() && !isGenericCameraLabel(it) }
        if (targets.isEmpty()) return null

        val bonded = try {
            btAdapter.bondedDevices.orEmpty()
        } catch (_: SecurityException) {
            emptySet()
        } catch (_: Exception) {
            emptySet()
        }
        for (dev in bonded) {
            val devType = try {
                dev.type
            } catch (_: SecurityException) {
                BluetoothDevice.DEVICE_TYPE_UNKNOWN
            }
            if (devType != BluetoothDevice.DEVICE_TYPE_CLASSIC &&
                devType != BluetoothDevice.DEVICE_TYPE_DUAL
            ) {
                continue
            }
            val devName = try {
                dev.name?.trim()
            } catch (_: SecurityException) {
                null
            } ?: continue
            if (devName.isEmpty() ||
                (localAdapterName != null && devName.equals(localAdapterName, ignoreCase = true))
            ) {
                continue
            }
            if (targets.any { target -> classicNamesMatch(devName, target, null) }) {
                return dev
            }
        }
        return null
    }

    private fun removeBondSafely(device: BluetoothDevice): Boolean {
        return try {
            val method = device.javaClass.getMethod("removeBond")
            val result = (method.invoke(device) as? Boolean) ?: false
            emitGattLog(
                if (result) "INFO" else "ERR",
                "",
                ByteArray(0),
                "Classic BT removeBond(${device.address}) returned $result",
            )
            result
        } catch (e: Exception) {
            emitGattLog(
                "ERR",
                "",
                ByteArray(0),
                "Classic BT removeBond(${device.address}) threw ${e.javaClass.simpleName}: ${e.message}",
            )
            false
        }
    }

    fun pairClassicCamera(
        cameraName: String,
        serverDeviceName: String?,
        timeoutMs: Long = 45_000L,
        forceRebond: Boolean = false,
        onResult: (Boolean) -> Unit,
    ) {
        val btAdapter = adapter
        if (btAdapter == null || !hasBleConnectPermission() || !hasBleScanPermission()) {
            onResult(false)
            return
        }
        val enabled = try {
            btAdapter.isEnabled
        } catch (_: SecurityException) {
            false
        } catch (_: Exception) {
            false
        }
        if (!enabled) {
            onResult(false)
            return
        }
        if (cameraName.isBlank() && serverDeviceName.isNullOrBlank()) {
            onResult(false)
            return
        }

        val localAdapterName = try {
            btAdapter.name?.trim()?.takeIf { it.isNotEmpty() }
        } catch (_: SecurityException) {
            null
        } catch (_: Exception) {
            null
        }

        // 1. Check for an already-bonded Classic/Dual device matching the camera.
        val existingBonded = findBondedClassicDevice(
            btAdapter = btAdapter,
            localAdapterName = localAdapterName,
            cameraName,
            serverDeviceName,
        )
        if (existingBonded != null) {
            val bondedName = try {
                existingBonded.name?.trim()
            } catch (_: SecurityException) {
                null
            } ?: cameraName
            if (!forceRebond) {
                emitGattLog(
                    "INFO",
                    "",
                    ByteArray(0),
                    "Classic BT already bonded with $bondedName (${existingBonded.address})",
                )
                onResult(true)
                return
            }

            // Fresh manual pairing requested while Android still holds a stale Classic bond:
            // remove the stale bond first so Android actually triggers a fresh 6-digit SSP pairing
            // prompt on both the phone and the camera LCD.
            cleanupClassicPairing()
            stopScan()
            val staleAddr = existingBonded.address?.uppercase()
            emitGattLog(
                "INFO",
                "",
                ByteArray(0),
                "Fresh pairing requested; removing stale Classic BT bond for $bondedName ($staleAddr)",
            )
            if (!removeBondSafely(existingBonded)) {
                emitBleError(
                    status = -1,
                    operation = "removeBond",
                    detail = "手机系统蓝牙仍保留旧的「$bondedName」配对记录且无法自动清除，请先在手机「设置 → 蓝牙」中取消配对该相机后再点配对",
                )
                onResult(false)
                return
            }

            val unbondDone = AtomicBoolean(false)
            var unbondReceiver: BroadcastReceiver? = null
            lateinit var unbondPoll: Runnable
            val unbondTimeout = Runnable {
                if (!unbondDone.compareAndSet(false, true)) return@Runnable
                mainHandler.removeCallbacks(unbondPoll)
                unbondReceiver?.let {
                    try {
                        context.unregisterReceiver(it)
                    } catch (_: Exception) {
                    }
                }
                val stillBonded = try {
                    existingBonded.bondState != BluetoothDevice.BOND_NONE
                } catch (_: SecurityException) {
                    true
                }
                if (stillBonded) {
                    emitBleError(
                        status = -1,
                        operation = "removeBond",
                        detail = "清除手机系统蓝牙中的旧「$bondedName」配对记录超时，请先在手机「设置 → 蓝牙」中手动取消配对后再点配对",
                    )
                    onResult(false)
                } else {
                    mainHandler.postDelayed({
                        startClassicDiscoveryAndBond(
                            btAdapter = btAdapter,
                            localAdapterName = localAdapterName,
                            cameraName = cameraName,
                            serverDeviceName = serverDeviceName,
                            staleClassicAddress = staleAddr,
                            forceRebond = true,
                            timeoutMs = timeoutMs,
                            onResult = onResult,
                        )
                    }, 450L)
                }
            }

            fun onUnbondCleared() {
                if (!unbondDone.compareAndSet(false, true)) return
                mainHandler.removeCallbacks(unbondPoll)
                mainHandler.removeCallbacks(unbondTimeout)
                unbondReceiver?.let {
                    try {
                        context.unregisterReceiver(it)
                    } catch (_: Exception) {
                    }
                }
                emitGattLog(
                    "INFO",
                    "",
                    ByteArray(0),
                    "Cleared stale Classic BT bond for $bondedName ($staleAddr); starting fresh Classic pairing",
                )
                mainHandler.postDelayed({
                    startClassicDiscoveryAndBond(
                        btAdapter = btAdapter,
                        localAdapterName = localAdapterName,
                        cameraName = cameraName,
                        serverDeviceName = serverDeviceName,
                        staleClassicAddress = staleAddr,
                        forceRebond = true,
                        timeoutMs = timeoutMs,
                        onResult = onResult,
                    )
                }, 450L)
            }

            unbondPoll = Runnable {
                if (unbondDone.get()) return@Runnable
                val state = try {
                    existingBonded.bondState
                } catch (_: SecurityException) {
                    BluetoothDevice.BOND_BONDED
                }
                if (state == BluetoothDevice.BOND_NONE) {
                    onUnbondCleared()
                } else {
                    mainHandler.postDelayed(unbondPoll, 250L)
                }
            }

            val receiver = object : BroadcastReceiver() {
                override fun onReceive(ctx: Context?, intent: Intent?) {
                    if (intent?.action != BluetoothDevice.ACTION_BOND_STATE_CHANGED) return
                    val dev = extractBluetoothDevice(intent) ?: return
                    if (staleAddr != null && !dev.address.equals(staleAddr, ignoreCase = true)) return
                    val state = intent.getIntExtra(BluetoothDevice.EXTRA_BOND_STATE, BluetoothDevice.ERROR)
                    if (state == BluetoothDevice.BOND_NONE) {
                        onUnbondCleared()
                    }
                }
            }
            unbondReceiver = receiver
            try {
                ContextCompat.registerReceiver(
                    context,
                    receiver,
                    IntentFilter(BluetoothDevice.ACTION_BOND_STATE_CHANGED),
                    ContextCompat.RECEIVER_EXPORTED,
                )
            } catch (_: Exception) {
                unbondReceiver = null
            }

            val initialState = try {
                existingBonded.bondState
            } catch (_: SecurityException) {
                BluetoothDevice.BOND_BONDED
            }
            if (initialState == BluetoothDevice.BOND_NONE) {
                onUnbondCleared()
            } else {
                mainHandler.postDelayed(unbondPoll, 250L)
                mainHandler.postDelayed(unbondTimeout, 3_500L)
            }
            return
        }

        startClassicDiscoveryAndBond(
            btAdapter = btAdapter,
            localAdapterName = localAdapterName,
            cameraName = cameraName,
            serverDeviceName = serverDeviceName,
            staleClassicAddress = null,
            forceRebond = forceRebond,
            timeoutMs = timeoutMs,
            onResult = onResult,
        )
    }

    private fun startClassicDiscoveryAndBond(
        btAdapter: BluetoothAdapter,
        localAdapterName: String?,
        cameraName: String,
        serverDeviceName: String?,
        staleClassicAddress: String?,
        forceRebond: Boolean,
        timeoutMs: Long,
        onResult: (Boolean) -> Unit,
    ) {
        // 2. Clean up any prior classic pairing attempt and stop LE scanning so BR/EDR inquiry succeeds.
        cleanupClassicPairing()
        stopScan()
        try {
            if (btAdapter.isDiscovering) {
                btAdapter.cancelDiscovery()
            }
        } catch (_: SecurityException) {
        } catch (_: Exception) {
        }

        val done = AtomicBoolean(false)

        fun completeClassic(success: Boolean) {
            if (!done.compareAndSet(false, true)) return
            val receiverToUnregister: BroadcastReceiver?
            val timeoutToCancel: Runnable?
            val callbackToInvoke: ((Boolean) -> Unit)?
            synchronized(classicLock) {
                receiverToUnregister = classicPairReceiver
                classicPairReceiver = null
                timeoutToCancel = classicPairTimeout
                classicPairTimeout = null
                callbackToInvoke = classicPairCallback
                classicPairCallback = null
                if (classicPairDone === done) {
                    classicPairDone = null
                }
                bondingClassicAddress = null
            }
            timeoutToCancel?.let { mainHandler.removeCallbacks(it) }
            if (receiverToUnregister != null) {
                try {
                    context.unregisterReceiver(receiverToUnregister)
                } catch (_: IllegalArgumentException) {
                } catch (_: Exception) {
                }
            }
            if (hasBleScanPermission()) {
                try {
                    if (btAdapter.isDiscovering) {
                        btAdapter.cancelDiscovery()
                    }
                } catch (_: SecurityException) {
                } catch (_: Exception) {
                }
            }
            callbackToInvoke?.invoke(success)
        }

        val receiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                if (intent == null || done.get()) return
                when (intent.action) {
                    BluetoothDevice.ACTION_FOUND,
                    BluetoothDevice.ACTION_NAME_CHANGED -> {
                        val alreadyBonding = synchronized(classicLock) {
                            bondingClassicAddress != null
                        }
                        if (alreadyBonding) return
                        val found = extractBluetoothDevice(intent) ?: return
                        val addressMatchesStale = !staleClassicAddress.isNullOrEmpty() &&
                            found.address?.equals(staleClassicAddress, ignoreCase = true) == true
                        val foundName = try {
                            found.name?.trim()?.takeIf { it.isNotEmpty() }
                        } catch (_: SecurityException) {
                            null
                        } ?: intent.getStringExtra(BluetoothDevice.EXTRA_NAME)
                            ?.trim()
                            ?.takeIf { it.isNotEmpty() }
                            ?: (if (addressMatchesStale) cameraName else return)
                        if (!addressMatchesStale) {
                            if (localAdapterName != null &&
                                foundName.equals(localAdapterName, ignoreCase = true)
                            ) {
                                return
                            }
                            if (!classicNamesMatch(foundName, cameraName, serverDeviceName)) {
                                return
                            }
                        }
                        val foundType = try {
                            found.type
                        } catch (_: SecurityException) {
                            BluetoothDevice.DEVICE_TYPE_UNKNOWN
                        }
                        if (foundType == BluetoothDevice.DEVICE_TYPE_LE) {
                            emitGattLog(
                                "INFO",
                                "",
                                ByteArray(0),
                                "Classic BT ignoring LE-only candidate $foundName (${found.address}, type=$foundType)",
                            )
                            return
                        }

                        if (hasBleScanPermission()) {
                            try {
                                btAdapter.cancelDiscovery()
                            } catch (_: SecurityException) {
                            } catch (_: Exception) {
                            }
                        }

                        val currentBondState = try {
                            found.bondState
                        } catch (_: SecurityException) {
                            BluetoothDevice.BOND_NONE
                        }
                        if (currentBondState == BluetoothDevice.BOND_BONDED) {
                            if (forceRebond) {
                                emitBleError(
                                    status = -1,
                                    operation = "createBond",
                                    detail = "手机系统蓝牙仍保留旧的「$foundName」配对记录，请先在手机「设置 → 蓝牙」中取消配对后重试",
                                )
                                completeClassic(false)
                                return
                            }
                            emitGattLog(
                                "INFO",
                                "",
                                ByteArray(0),
                                "Classic BT found already-bonded $foundName (${found.address})",
                            )
                            completeClassic(true)
                            return
                        }

                        val addr = found.address?.uppercase()
                        synchronized(classicLock) {
                            bondingClassicAddress = addr
                        }
                        emitGattLog(
                            "INFO",
                            "",
                            ByteArray(0),
                            "Classic BT found $foundName (${found.address}, type=$foundType); initiating createBond()",
                        )
                        if (currentBondState != BluetoothDevice.BOND_BONDING) {
                            val bondStarted = try {
                                found.createBond()
                            } catch (_: SecurityException) {
                                false
                            } catch (_: Exception) {
                                false
                            }
                            if (!bondStarted) {
                                emitGattLog(
                                    "ERR",
                                    "",
                                    ByteArray(0),
                                    "Classic BT createBond() returned false for ${found.address}",
                                )
                                completeClassic(false)
                            }
                        }
                    }

                    BluetoothAdapter.ACTION_DISCOVERY_FINISHED -> {
                        val shouldRestart = synchronized(classicLock) {
                            !done.get() && bondingClassicAddress == null
                        }
                        if (!shouldRestart) return
                        val adapterStillOn = try {
                            btAdapter.isEnabled
                        } catch (_: SecurityException) {
                            false
                        } catch (_: Exception) {
                            false
                        }
                        if (!adapterStillOn) {
                            completeClassic(false)
                            return
                        }
                        emitGattLog(
                            "INFO",
                            "",
                            ByteArray(0),
                            "Classic BT discovery finished without match; restarting discovery",
                        )
                        val restarted = try {
                            btAdapter.startDiscovery()
                        } catch (_: SecurityException) {
                            false
                        } catch (_: Exception) {
                            false
                        }
                        if (!restarted) {
                            completeClassic(false)
                        }
                    }

                    BluetoothDevice.ACTION_BOND_STATE_CHANGED -> {
                        val targetAddr = synchronized(classicLock) { bondingClassicAddress } ?: return
                        val device = extractBluetoothDevice(intent) ?: return
                        if (!device.address.equals(targetAddr, ignoreCase = true)) {
                            return
                        }
                        val bondState = intent.getIntExtra(
                            BluetoothDevice.EXTRA_BOND_STATE,
                            BluetoothDevice.ERROR,
                        )
                        val prevState = intent.getIntExtra(
                            BluetoothDevice.EXTRA_PREVIOUS_BOND_STATE,
                            BluetoothDevice.ERROR,
                        )
                        when (bondState) {
                            BluetoothDevice.BOND_BONDING -> {
                                emitGattLog(
                                    "INFO",
                                    "",
                                    ByteArray(0),
                                    "Classic BT bonding in progress with ${device.address} (prev=$prevState)",
                                )
                            }
                            BluetoothDevice.BOND_BONDED -> {
                                emitGattLog(
                                    "INFO",
                                    "",
                                    ByteArray(0),
                                    "Classic BT bonded with ${device.address}",
                                )
                                completeClassic(true)
                            }
                            BluetoothDevice.BOND_NONE -> {
                                if (prevState == BluetoothDevice.BOND_BONDING) {
                                    emitGattLog(
                                        "ERR",
                                        "",
                                        ByteArray(0),
                                        "Classic BT bond failed/rejected for ${device.address}",
                                    )
                                    completeClassic(false)
                                }
                            }
                        }
                    }
                }
            }
        }

        val clampedTimeoutMs = timeoutMs.coerceAtLeast(1_000L)
        val timeoutRunnable = Runnable {
            emitGattLog(
                "ERR",
                "",
                ByteArray(0),
                "Classic BT pairing timed out after ${clampedTimeoutMs}ms",
            )
            completeClassic(false)
        }

        synchronized(classicLock) {
            classicPairReceiver = receiver
            classicPairTimeout = timeoutRunnable
            classicPairCallback = onResult
            classicPairDone = done
            bondingClassicAddress = null
        }

        val filter = IntentFilter().apply {
            addAction(BluetoothDevice.ACTION_FOUND)
            addAction(BluetoothDevice.ACTION_NAME_CHANGED)
            addAction(BluetoothAdapter.ACTION_DISCOVERY_FINISHED)
            addAction(BluetoothDevice.ACTION_BOND_STATE_CHANGED)
        }
        try {
            // Android 14-16 (API 34-36) dispatches system Bluetooth broadcasts (ACTION_FOUND, ACTION_NAME_CHANGED, ACTION_DISCOVERY_FINISHED, ACTION_BOND_STATE_CHANGED) from com.android.bluetooth (UID 1002); RECEIVER_NOT_EXPORTED silently drops them (verified live on Android 16).
            ContextCompat.registerReceiver(
                context,
                receiver,
                filter,
                ContextCompat.RECEIVER_EXPORTED,
            )
        } catch (_: Exception) {
            completeClassic(false)
            return
        }

        mainHandler.postDelayed(timeoutRunnable, clampedTimeoutMs)

        emitGattLog(
            "INFO",
            "",
            ByteArray(0),
            "Starting Classic BT discovery for $cameraName" +
                if (!serverDeviceName.isNullOrBlank()) " / $serverDeviceName" else "",
        )
        val discoveryStarted = try {
            btAdapter.startDiscovery()
        } catch (_: SecurityException) {
            false
        } catch (_: Exception) {
            false
        }
        if (!discoveryStarted) {
            emitGattLog(
                "ERR",
                "",
                ByteArray(0),
                "Classic BT startDiscovery() failed",
            )
            completeClassic(false)
        }
    }

    fun cleanupClassicPairing() {
        val receiverToUnregister: BroadcastReceiver?
        val timeoutToCancel: Runnable?
        val callbackToFail: ((Boolean) -> Unit)?
        synchronized(classicLock) {
            val done = classicPairDone
            val shouldFailCallback = done?.compareAndSet(false, true) ?: false
            receiverToUnregister = classicPairReceiver
            classicPairReceiver = null
            timeoutToCancel = classicPairTimeout
            classicPairTimeout = null
            callbackToFail = if (shouldFailCallback) classicPairCallback else null
            classicPairCallback = null
            classicPairDone = null
            bondingClassicAddress = null
        }
        timeoutToCancel?.let { mainHandler.removeCallbacks(it) }
        if (receiverToUnregister != null) {
            try {
                context.unregisterReceiver(receiverToUnregister)
            } catch (_: IllegalArgumentException) {
            } catch (_: Exception) {
            }
        }
        if (hasBleScanPermission()) {
            try {
                if (adapter?.isDiscovering == true) {
                    adapter?.cancelDiscovery()
                }
            } catch (_: SecurityException) {
            } catch (_: Exception) {
            }
        }
        callbackToFail?.invoke(false)
    }

    private fun extractBluetoothDevice(intent: Intent): BluetoothDevice? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE, BluetoothDevice::class.java)
        } else {
            @Suppress("DEPRECATION")
            intent.getParcelableExtra(BluetoothDevice.EXTRA_DEVICE)
        }
    }

    fun requestMtu(mtu: Int = PREFERRED_MTU, onResult: (Boolean) -> Unit) {
        if (!hasBleConnectPermission()) {
            onResult(false)
            return
        }
        synchronized(gattLock) {
            if (activeGatt == null) {
                onResult(false)
                return
            }
            gattOpQueue.addLast(GattOp.RequestMtu(mtu = mtu, onComplete = onResult))
        }
        drainGattOpQueue()
    }

    fun enableSubscription(
        charUuid: String,
        indication: Boolean,
        onResult: (Boolean) -> Unit,
    ) {
        if (!hasBleConnectPermission()) {
            onResult(false)
            return
        }
        val normalizedUuid = charUuid.trim().lowercase()
        if (normalizedUuid.isEmpty()) {
            onResult(false)
            return
        }
        synchronized(gattLock) {
            if (activeGatt == null) {
                onResult(false)
                return
            }
            val ch = characteristics[normalizedUuid] ?: run {
                onResult(false)
                return
            }
            val enableValue = resolveCccdEnableValue(ch.properties, indication)
            gattOpQueue.addLast(
                GattOp.EnableSubscription(
                    charUuid = ch.uuid.toString(),
                    characteristic = ch,
                    enableValue = enableValue,
                    onComplete = onResult,
                ),
            )
        }
        drainGattOpQueue()
    }

    fun writeCharacteristic(
        charUuid: String,
        bytes: ByteArray,
        onResult: ((Boolean) -> Unit)? = null,
    ): Boolean {
        if (!hasBleConnectPermission()) {
            onResult?.invoke(false)
            return false
        }
        synchronized(gattLock) {
            if (activeGatt == null) {
                onResult?.invoke(false)
                return false
            }
            val ch = characteristics[charUuid.trim().lowercase()]
            if (ch == null) {
                onResult?.invoke(false)
                return false
            }
            gattOpQueue.addLast(
                GattOp.WriteCharacteristic(
                    charUuid = charUuid,
                    characteristic = ch,
                    bytes = bytes.copyOf(),
                    onComplete = onResult,
                ),
            )
        }
        drainGattOpQueue()
        return true
    }

    fun readCharacteristic(charUuid: String, onResult: (ByteArray?) -> Unit) {
        if (!hasBleConnectPermission()) {
            onResult(null)
            return
        }
        synchronized(gattLock) {
            if (activeGatt == null) {
                onResult(null)
                return
            }
            val ch = characteristics[charUuid.trim().lowercase()] ?: run {
                onResult(null)
                return
            }
            gattOpQueue.addLast(
                GattOp.ReadCharacteristic(
                    charUuid = ch.uuid.toString(),
                    characteristic = ch,
                    onComplete = onResult,
                ),
            )
        }
        drainGattOpQueue()
    }

    fun setGpsSyncEnabled(enabled: Boolean) {
        val lm = locationManager ?: run {
            gpsEnabled = false
            return
        }
        if (enabled) {
            if (!hasLocationPermission()) {
                gpsEnabled = false
                return
            }
            gpsEnabled = true
            try {
                lm.removeUpdates(locationListener)
            } catch (_: SecurityException) {
            } catch (_: Exception) {
            }
            var requestedAny = false
            var bestLastKnown: android.location.Location? = null
            val nowMs = System.currentTimeMillis()
            val providers = listOf(LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER)
            for (provider in providers) {
                try {
                    if (lm.allProviders.contains(provider)) {
                        lm.requestLocationUpdates(
                            provider,
                            5000L,
                            5f,
                            locationListener,
                            Looper.getMainLooper(),
                        )
                        requestedAny = true
                        val last = lm.getLastKnownLocation(provider)
                        val ageMs = if (last != null) nowMs - last.time else -1L
                        if (last != null && ageMs in 0L..(5L * 60L * 1000L)) {
                            if (bestLastKnown == null || last.time > bestLastKnown.time) {
                                bestLastKnown = last
                            }
                        }
                    }
                } catch (_: SecurityException) {
                } catch (_: Exception) {
                }
            }
            if (!requestedAny) {
                gpsEnabled = false
            } else if (bestLastKnown != null) {
                locationListener.onLocationChanged(bestLastKnown)
            }
        } else {
            gpsEnabled = false
            try {
                lm.removeUpdates(locationListener)
            } catch (_: SecurityException) {
            } catch (_: Exception) {
            }
        }
    }

    fun triggerWifiWakeup(
        characteristicUuid: String? = null,
        payloadBytes: ByteArray? = null,
        onResult: ((Boolean) -> Unit)? = null,
    ): Boolean {
        val targetUuid = characteristicUuid?.takeIf { it.isNotBlank() } ?: DEFAULT_WIFI_CONTROL_UUID
        val payload = when {
            payloadBytes != null -> {
                if (payloadBytes.isEmpty()) {
                    onResult?.invoke(false)
                    return false
                }
                payloadBytes
            }
            characteristicUuid.isNullOrBlank() ||
                characteristicUuid.equals(DEFAULT_WIFI_CONTROL_UUID, ignoreCase = true) -> {
                byteArrayOf(0x01)
            }
            else -> {
                onResult?.invoke(false)
                return false
            }
        }
        return writeCharacteristic(targetUuid, payload, onResult)
    }

    private fun scheduleDeepSleepWakePulseDisconnect(gatt: BluetoothGatt) {
        emitGattLog(
            "INFO",
            "",
            ByteArray(0),
            "Deep-sleep wake pulse ACL connected; holding ${DEEP_SLEEP_PULSE_HOLD_MS}ms before graceful disconnect",
        )
        val pulseRunnable = Runnable {
            val callbackToInvoke: ((Boolean) -> Unit)?
            synchronized(gattLock) {
                deepSleepPulseRunnable = null
                if (activeGatt !== gatt || !activeConnectDeepSleepWakePulse) {
                    return@Runnable
                }
                activeGatt = null
                characteristics.clear()
                connectInProgress = false
                activeConnectDeepSleepWakePulse = false
                deepSleepPulseConnected = false
                activeConnectRequiredServiceUuid = null
                callbackToInvoke = connectCallback
                connectCallback = null
            }
            gracefulDisconnectAndClose(gatt) {
                callbackToInvoke?.invoke(true)
            }
        }
        synchronized(gattLock) {
            cancelDeepSleepPulseRunnableLocked()
            deepSleepPulseRunnable = pulseRunnable
        }
        mainHandler.postDelayed(pulseRunnable, DEEP_SLEEP_PULSE_HOLD_MS)
    }

    private fun cancelDeepSleepPulseRunnableLocked() {
        deepSleepPulseRunnable?.let { mainHandler.removeCallbacks(it) }
        deepSleepPulseRunnable = null
    }

    private fun gracefulDisconnectAndClose(
        gatt: BluetoothGatt,
        onClosed: (() -> Unit)? = null,
    ) {
        val timeoutRunnable = Runnable {
            finishGracefulClose(gatt)
        }
        synchronized(gattLock) {
            val existing = closingGatts[gatt]
            if (existing != null) {
                if (onClosed != null) {
                    existing.callbacks.add(onClosed)
                }
                return
            }
            val callbacks = ArrayList<() -> Unit>()
            if (onClosed != null) {
                callbacks.add(onClosed)
            }
            closingGatts[gatt] = ClosingGattEntry(
                gatt = gatt,
                timeoutRunnable = timeoutRunnable,
                callbacks = callbacks,
            )
        }
        mainHandler.postDelayed(timeoutRunnable, GRACEFUL_DISCONNECT_TIMEOUT_MS)
        val disconnectDispatched = disconnectGattSafely(gatt)
        if (!disconnectDispatched) {
            finishGracefulClose(gatt)
        }
    }

    private fun finishGracefulClose(gatt: BluetoothGatt) {
        val entry = synchronized(gattLock) { closingGatts.remove(gatt) } ?: return
        mainHandler.removeCallbacks(entry.timeoutRunnable)
        closeGattSafely(gatt)
        for (cb in entry.callbacks) {
            cb.invoke()
        }
    }

    private fun refreshGattCache(gatt: BluetoothGatt): Boolean {
        return try {
            val method = gatt.javaClass.getMethod("refresh")
            (method.invoke(gatt) as? Boolean) == true
        } catch (_: Exception) {
            false
        }
    }

    private fun startDiscoverServicesOrDisconnect(gatt: BluetoothGatt) {
        val discoveredStarted = if (hasBleConnectPermission()) {
            try {
                gatt.discoverServices()
            } catch (_: SecurityException) {
                false
            } catch (_: Exception) {
                false
            }
        } else {
            false
        }
        if (!discoveredStarted) {
            emitBleError(
                status = -1,
                operation = "discoverServices",
                detail = "gatt.discoverServices() returned false",
            )
            val pendingConnect: ((Boolean) -> Unit)?
            val cancelledOps: List<GattOp>
            var shouldEmitDisconnected = false
            synchronized(gattLock) {
                if (activeGatt === gatt) {
                    activeGatt = null
                    characteristics.clear()
                    connectInProgress = false
                    activeConnectRequiredServiceUuid = null
                    pendingConnect = connectCallback
                    connectCallback = null
                    cancelledOps = drainPendingOpsLocked()
                    shouldEmitDisconnected = true
                } else {
                    pendingConnect = null
                    cancelledOps = emptyList()
                }
            }
            if (shouldEmitDisconnected) {
                emitEvent(mapOf("type" to "ble_state", "state" to "disconnected"))
            }
            gracefulDisconnectAndClose(gatt) {
                pendingConnect?.invoke(false)
            }
            failOps(cancelledOps)
        }
    }

    private fun handleCharacteristicChanged(
        characteristic: BluetoothGattCharacteristic,
        value: ByteArray,
    ) {
        val uuid = characteristic.uuid.toString()
        emitGattLog("RX", uuid, value, "Notification received")
        emitEvent(
            mapOf(
                "type" to "ble_characteristic_changed",
                "characteristicUuid" to uuid.lowercase(),
                "bytes" to value.map { it.toInt() and 0xFF },
            ),
        )
    }

    private fun handleCharacteristicRead(
        characteristic: BluetoothGattCharacteristic,
        value: ByteArray?,
        status: Int,
    ) {
        if (status == BluetoothGatt.GATT_SUCCESS) {
            emitGattLog(
                "RX",
                characteristic.uuid.toString(),
                value ?: ByteArray(0),
                "Read completed (${describeGattStatus(status)})",
            )
        } else {
            emitBleError(
                status = status,
                operation = "readCharacteristic",
                uuid = characteristic.uuid.toString(),
            )
        }
        val finished: GattOp.ReadCharacteristic?
        synchronized(gattLock) {
            val current = inFlightOp
            if (current is GattOp.ReadCharacteristic) {
                finished = current
                inFlightOp = null
                cancelOpTimeoutLocked()
            } else {
                finished = null
            }
        }
        finished?.onComplete?.invoke(value)
        drainGattOpQueue()
    }

    private fun handleDisconnected(gatt: BluetoothGatt) {
        val pendingConnect: ((Boolean) -> Unit)?
        val cancelledOps: List<GattOp>
        var shouldEmitDisconnected = false
        synchronized(gattLock) {
            if (activeGatt === gatt) {
                cancelDeepSleepPulseRunnableLocked()
                activeGatt = null
                characteristics.clear()
                connectInProgress = false
                activeConnectRequiredServiceUuid = null
                activeConnectDeepSleepWakePulse = false
                deepSleepPulseConnected = false
                pendingConnect = connectCallback
                connectCallback = null
                cancelledOps = drainPendingOpsLocked()
                shouldEmitDisconnected = true
            } else {
                pendingConnect = null
                cancelledOps = emptyList()
            }
        }
        if (shouldEmitDisconnected) {
            emitEvent(mapOf("type" to "ble_state", "state" to "disconnected"))
        }
        pendingConnect?.invoke(false)
        failOps(cancelledOps)
    }

    fun enableNotifications(
        gatt: BluetoothGatt,
        characteristic: BluetoothGattCharacteristic,
    ): Boolean {
        val props = characteristic.properties
        val hasNotify = (props and BluetoothGattCharacteristic.PROPERTY_NOTIFY) != 0
        val hasIndicate = (props and BluetoothGattCharacteristic.PROPERTY_INDICATE) != 0
        if (!hasNotify && !hasIndicate) return false
        val enableValue = if (hasIndicate) {
            BluetoothGattDescriptor.ENABLE_INDICATION_VALUE
        } else {
            BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE
        }
        return writeCccdDescriptor(gatt, characteristic, enableValue)
    }

    private fun writeCccdDescriptor(
        gatt: BluetoothGatt,
        characteristic: BluetoothGattCharacteristic,
        enableValue: ByteArray,
    ): Boolean {
        if (!hasBleConnectPermission()) return false
        val localEnabled = try {
            gatt.setCharacteristicNotification(characteristic, true)
        } catch (_: SecurityException) {
            false
        } catch (_: Exception) {
            false
        }
        if (!localEnabled) return false

        val cccd = characteristic.getDescriptor(UUID.fromString(CCCD_UUID)) ?: return false
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                gatt.writeDescriptor(cccd, enableValue) == BluetoothGatt.GATT_SUCCESS
            } else {
                @Suppress("DEPRECATION")
                cccd.value = enableValue
                @Suppress("DEPRECATION")
                gatt.writeDescriptor(cccd)
            }
        } catch (_: SecurityException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    private fun drainGattOpQueue() {
        while (true) {
            val next: GattOp
            val gatt: BluetoothGatt?
            synchronized(gattLock) {
                if (inFlightOp != null || connectInProgress) return
                next = gattOpQueue.removeFirstOrNull() ?: return
                gatt = activeGatt
                if (gatt != null) {
                    inFlightOp = next
                    scheduleOpTimeoutLocked(next)
                }
            }

            if (gatt == null) {
                failOp(next)
                continue
            }

            val started = dispatchGattOp(gatt, next)
            if (started) {
                when (next) {
                    is GattOp.EnableSubscription -> {
                        val modeLabel = if (next.enableValue.contentEquals(BluetoothGattDescriptor.ENABLE_INDICATION_VALUE)) {
                            "indicate"
                        } else {
                            "notify"
                        }
                        emitGattLog("TX", next.charUuid, next.enableValue, "Enabling CCCD $modeLabel")
                    }
                    is GattOp.WriteCharacteristic ->
                        emitGattLog("TX", next.charUuid, next.bytes, "Write dispatched")
                    is GattOp.ReadCharacteristic ->
                        emitGattLog("TX", next.charUuid, ByteArray(0), "Read dispatched")
                    is GattOp.RequestMtu ->
                        emitGattLog("INFO", "", ByteArray(0), "Requesting MTU ${next.mtu}")
                }
                return
            }

            val ownedByUs: Boolean
            synchronized(gattLock) {
                if (inFlightOp === next) {
                    inFlightOp = null
                    cancelOpTimeoutLocked()
                    ownedByUs = true
                } else {
                    ownedByUs = false
                }
            }
            if (ownedByUs) {
                emitGattLog("TX", next.charUuid, ByteArray(0), "GATT op dispatch failed")
                failOp(next)
            }
        }
    }

    private fun dispatchGattOp(gatt: BluetoothGatt, op: GattOp): Boolean {
        if (!hasBleConnectPermission()) return false
        return try {
            when (op) {
                is GattOp.RequestMtu -> gatt.requestMtu(op.mtu)
                is GattOp.EnableSubscription -> writeCccdDescriptor(gatt, op.characteristic, op.enableValue)
                is GattOp.ReadCharacteristic -> gatt.readCharacteristic(op.characteristic)
                is GattOp.WriteCharacteristic -> {
                    val props = op.characteristic.properties
                    val writeType = if ((props and BluetoothGattCharacteristic.PROPERTY_WRITE) == 0 &&
                        (props and BluetoothGattCharacteristic.PROPERTY_WRITE_NO_RESPONSE) != 0
                    ) {
                        BluetoothGattCharacteristic.WRITE_TYPE_NO_RESPONSE
                    } else {
                        BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        gatt.writeCharacteristic(
                            op.characteristic,
                            op.bytes,
                            writeType,
                        ) == BluetoothGatt.GATT_SUCCESS
                    } else {
                        op.characteristic.writeType = writeType
                        @Suppress("DEPRECATION")
                        op.characteristic.value = op.bytes
                        @Suppress("DEPRECATION")
                        gatt.writeCharacteristic(op.characteristic)
                    }
                }
            }
        } catch (_: SecurityException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    private fun scheduleOpTimeoutLocked(op: GattOp) {
        cancelOpTimeoutLocked()
        val timeoutRunnable = Runnable {
            val timedOut: Boolean
            synchronized(gattLock) {
                if (inFlightOp === op) {
                    inFlightOp = null
                    pendingOpTimeout = null
                    timedOut = true
                } else {
                    timedOut = false
                }
            }
            if (timedOut) {
                emitGattLog("TX", op.charUuid, ByteArray(0), "GATT op timed out (${GATT_OP_TIMEOUT_MS}ms)")
                failOp(op)
                drainGattOpQueue()
            }
        }
        pendingOpTimeout = timeoutRunnable
        mainHandler.postDelayed(timeoutRunnable, GATT_OP_TIMEOUT_MS)
    }

    private fun cancelOpTimeoutLocked() {
        pendingOpTimeout?.let { mainHandler.removeCallbacks(it) }
        pendingOpTimeout = null
    }

    private fun cancelPendingCccdRetryLocked() {
        pendingCccdRetryRunnable?.let { mainHandler.removeCallbacks(it) }
        pendingCccdRetryRunnable = null
    }

    private fun drainPendingOpsLocked(): List<GattOp> {
        cancelOpTimeoutLocked()
        cancelPendingCccdRetryLocked()
        val pending = ArrayList<GattOp>(gattOpQueue.size + 1)
        inFlightOp?.let { pending.add(it) }
        inFlightOp = null
        while (gattOpQueue.isNotEmpty()) {
            pending.add(gattOpQueue.removeFirst())
        }
        return pending
    }

    private fun failOps(ops: List<GattOp>) {
        ops.forEach { failOp(it) }
    }

    private fun failOp(op: GattOp) {
        when (op) {
            is GattOp.RequestMtu -> op.onComplete(false)
            is GattOp.EnableSubscription -> op.onComplete(false)
            is GattOp.ReadCharacteristic -> op.onComplete(null)
            is GattOp.WriteCharacteristic -> op.onComplete?.invoke(false)
        }
    }

    private fun disconnectGattSafely(gatt: BluetoothGatt): Boolean {
        if (!hasBleConnectPermission()) return false
        return try {
            gatt.disconnect()
            true
        } catch (_: SecurityException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    private fun closeGattSafely(gatt: BluetoothGatt) {
        try {
            gatt.close()
        } catch (_: SecurityException) {
        } catch (_: Exception) {
        }
    }

    private fun emitBleError(
        status: Int,
        operation: String,
        uuid: String = "",
        detail: String = "",
    ) {
        val statusDesc = describeGattStatus(status)
        val message = buildString {
            append(operation)
            append(" failed: ")
            append(statusDesc)
            if (detail.isNotBlank()) {
                append(" — ")
                append(detail)
            }
        }
        emitGattLog("ERR", uuid, ByteArray(0), message)
        emitEvent(
            mapOf(
                "type" to "ble_error",
                "status" to status,
                "statusName" to statusDesc,
                "operation" to operation,
                "characteristicUuid" to uuid.lowercase(),
                "message" to message,
            ),
        )
    }

    private fun shortUuid(uuid: String): String {
        val lower = uuid.lowercase()
        return if (lower.length >= 8) lower.substring(4, 8) else lower
    }

    private fun emitGattLog(direction: String, uuid: String, bytes: ByteArray, note: String) {
        emitEvent(
            mapOf(
                "type" to "ble_gatt_log",
                "direction" to direction,
                "characteristicUuid" to uuid.lowercase(),
                "bytes" to bytes.map { it.toInt() and 0xFF },
                "note" to note,
            ),
        )
    }

    companion object {
        const val DEFAULT_WIFI_CONTROL_UUID = "00002005-3dd4-4255-8d62-6dc7b9bd5561"
        const val NIKON_AUTH_CHAR_UUID = "00002000-3dd4-4255-8d62-6dc7b9bd5561"
        const val NIKON_WAKEUP_CHAR_UUID = "00002005-3dd4-4255-8d62-6dc7b9bd5561"
        const val NIKON_SMART_DEVICE_SERVICE_UUID = "0000de00-3dd4-4255-8d62-6dc7b9bd5561"
        const val CANON_WIFI_SERVICE_UUID = "00010000-0000-1000-0000-d8492fffa821"
        const val CANON_HANDSHAKE_SERVICE_UUID = "00020000-0000-1000-0000-d8492fffa821"
        const val SONY_CAMERA_CONTROL_SERVICE_UUID = "8000ff00-ff00-ffff-ffff-ffffffffffff"
        const val SONY_REMOTE_CONTROL_SERVICE_UUID = "8000cc00-cc00-ffff-ffff-ffffffffffff"
        const val CCCD_UUID = "00002902-0000-1000-8000-00805f9b34fb"
        const val NIKON_MANUFACTURER_ID = 0x0399
        const val SONY_MANUFACTURER_ID = 0x012D
        const val CANON_MANUFACTURER_ID = 0x01A9
        const val GATT_INTERNAL_ERROR_RETRY_STATUS = 0x81 // 129
        const val GATT_REQUIRED_SERVICE_MISSING_STATUS = -2
        const val MAX_CCCD_INTERNAL_ERROR_RETRIES = 35
        const val CCCD_RETRY_DELAY_MS = 100L
        const val DEEP_SLEEP_PULSE_HOLD_MS = 50L
        const val GRACEFUL_DISCONNECT_TIMEOUT_MS = 1_500L
        const val SCAN_THROTTLE_WINDOW_MS = 30_000L
        const val MAX_SCANS_PER_WINDOW = 5
        private const val MAX_SCAN_THROTTLE_WAIT_MS = 6_000L
        private const val PREFERRED_MTU = 185
        private const val GATT_OP_TIMEOUT_MS = 5_000L
        private val CCCD_ENABLE_INDICATION = byteArrayOf(0x02, 0x00)
        private val CCCD_ENABLE_NOTIFICATION = byteArrayOf(0x01, 0x00)

        internal fun shouldRetryCccdStatus(status: Int, currentAttempt: Int): Boolean =
            status == GATT_INTERNAL_ERROR_RETRY_STATUS &&
                currentAttempt < MAX_CCCD_INTERNAL_ERROR_RETRIES

        internal fun hasRequiredService(
            requiredServiceUuid: String?,
            discoveredServiceCharCounts: Map<String, Int>,
        ): Boolean {
            val normalized = requiredServiceUuid?.trim()?.lowercase()
            if (normalized.isNullOrEmpty()) return true
            return (discoveredServiceCharCounts[normalized] ?: 0) > 0
        }

        internal fun computeScanThrottleDelayMs(
            recentStartTimestampsMs: List<Long>,
            nowMs: Long,
            maxScans: Int = MAX_SCANS_PER_WINDOW,
            windowMs: Long = SCAN_THROTTLE_WINDOW_MS,
        ): Long {
            val active = recentStartTimestampsMs.filter { nowMs - it in 0 until windowMs }.sorted()
            if (active.size < maxScans) return 0L
            val oldestBlocking = active[active.size - maxScans]
            return (oldestBlocking + windowMs - nowMs + 100L).coerceAtLeast(0L)
        }

        internal fun describeScanError(errorCode: Int): String = when (errorCode) {
            ScanCallback.SCAN_FAILED_ALREADY_STARTED -> "SCAN_FAILED_ALREADY_STARTED(1)"
            ScanCallback.SCAN_FAILED_APPLICATION_REGISTRATION_FAILED ->
                "SCAN_FAILED_APPLICATION_REGISTRATION_FAILED(2)"
            ScanCallback.SCAN_FAILED_INTERNAL_ERROR -> "SCAN_FAILED_INTERNAL_ERROR(3)"
            ScanCallback.SCAN_FAILED_FEATURE_UNSUPPORTED -> "SCAN_FAILED_FEATURE_UNSUPPORTED(4)"
            5 -> "SCAN_FAILED_OUT_OF_HARDWARE_RESOURCES(5)"
            6 -> "SCAN_FAILED_SCANNING_TOO_FREQUENTLY(6)"
            else -> "SCAN_FAILED($errorCode)"
        }

        @JvmStatic
        fun resolveCccdEnableValue(properties: Int, preferIndication: Boolean): ByteArray {
            val indicateValue =
                BluetoothGattDescriptor.ENABLE_INDICATION_VALUE ?: CCCD_ENABLE_INDICATION
            val notifyValue =
                BluetoothGattDescriptor.ENABLE_NOTIFICATION_VALUE ?: CCCD_ENABLE_NOTIFICATION
            val canIndicate = (properties and BluetoothGattCharacteristic.PROPERTY_INDICATE) != 0
            val canNotify = (properties and BluetoothGattCharacteristic.PROPERTY_NOTIFY) != 0
            return when {
                canIndicate && !canNotify -> indicateValue
                canNotify && !canIndicate -> notifyValue
                else -> if (preferIndication) indicateValue else notifyValue
            }
        }

        private fun normalizeClassicName(raw: String?): String {
            if (raw.isNullOrBlank()) return ""
            return raw.trim().lowercase().replace(Regex("[^a-z0-9]"), "")
        }

        internal fun isGenericCameraLabel(name: String?): Boolean {
            val lower = name?.trim()?.lowercase() ?: return false
            return lower == "nikon camera" ||
                lower == "sony camera" ||
                lower == "canon camera"
        }

        fun classicNamesMatch(candidate: String?, targetA: String?, targetB: String?): Boolean {
            val normCandidate = normalizeClassicName(candidate)
            if (normCandidate.isEmpty()) return false
            val targets = listOfNotNull(targetA, targetB)
                .map(::normalizeClassicName)
                .filter { it.isNotEmpty() }
            if (targets.isEmpty()) return false
            return targets.any { target ->
                if (normCandidate == target) return@any true
                val minLen = minOf(normCandidate.length, target.length)
                minLen >= 6 && (normCandidate.contains(target) || target.contains(normCandidate))
            }
        }

        internal fun isSonyCameraManufacturerData(bytes: ByteArray?): Boolean {
            return bytes != null &&
                bytes.size >= 2 &&
                (bytes[0].toInt() and 0xFF) == 0x03 &&
                (bytes[1].toInt() and 0xFF) == 0x00
        }

        internal fun isCameraDeviceName(name: String?): Boolean {
            val trimmed = name?.trim() ?: return false
            if (trimmed.isEmpty()) return false
            if (trimmed.startsWith("Z_", ignoreCase = true) ||
                trimmed.startsWith("Z ", ignoreCase = true)
            ) {
                return true
            }
            return listOf("nikon", "eos", "ilce", "fuji", "x2d").any { keyword ->
                trimmed.contains(keyword, ignoreCase = true)
            }
        }

        internal fun fallbackCameraNameForServiceUuids(serviceUuids: Collection<String>): String? {
            for (raw in serviceUuids) {
                when (raw.trim().lowercase()) {
                    NIKON_SMART_DEVICE_SERVICE_UUID -> return "Nikon Camera"
                    CANON_WIFI_SERVICE_UUID, CANON_HANDSHAKE_SERVICE_UUID -> return "Canon Camera"
                    SONY_CAMERA_CONTROL_SERVICE_UUID,
                    SONY_REMOTE_CONTROL_SERVICE_UUID,
                    -> return "Sony Camera"
                }
            }
            return null
        }

        internal fun describeGattStatus(status: Int): String = when (status) {
            BluetoothGatt.GATT_SUCCESS -> "GATT_SUCCESS(0)"
            BluetoothGatt.GATT_INSUFFICIENT_AUTHENTICATION ->
                "GATT_INSUFFICIENT_AUTHENTICATION(5: auth required)"
            8 -> "GATT_CONN_TIMEOUT(8)"
            BluetoothGatt.GATT_INSUFFICIENT_ENCRYPTION ->
                "GATT_INSUFFICIENT_ENCRYPTION(15: encryption required)"
            19 -> "GATT_REMOTE_USER_TERMINATED(19)"
            129 -> "GATT_INTERNAL_ERROR(129)"
            133 -> "GATT_ERROR(133)"
            147 -> "GATT_CONNECTION_TIMEOUT(147)"
            else -> "GATT_STATUS($status)"
        }
    }
}
