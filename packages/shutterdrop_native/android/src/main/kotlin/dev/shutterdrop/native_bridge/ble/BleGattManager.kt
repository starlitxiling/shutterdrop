package dev.shutterdrop.native_bridge.ble

import android.Manifest
import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCallback
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.content.pm.PackageManager
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.ParcelUuid
import androidx.core.content.ContextCompat
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

@SuppressLint("MissingPermission")
class BleGattManager(
    private val context: Context,
    private val emitEvent: (Map<String, Any?>) -> Unit,
) {
    private data class PendingWrite(
        val charUuid: String,
        val characteristic: BluetoothGattCharacteristic,
        val bytes: ByteArray,
        val onComplete: ((Boolean) -> Unit)? = null,
    )

    private val bluetoothManager =
        context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
    private val adapter: BluetoothAdapter? get() = bluetoothManager?.adapter
    private val locationManager =
        context.getSystemService(Context.LOCATION_SERVICE) as? LocationManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val gattLock = Any()

    private val discovered = ConcurrentHashMap<String, BluetoothDevice>()
    private val characteristics = ConcurrentHashMap<String, BluetoothGattCharacteristic>()
    private val writeQueue = ArrayDeque<PendingWrite>()

    private var activeGatt: BluetoothGatt? = null
    private var connectCallback: ((Boolean) -> Unit)? = null
    private var readCallback: ((ByteArray?) -> Unit)? = null
    private var writeInFlight = false
    private var inFlightWrite: PendingWrite? = null
    private var pendingWriteTimeout: Runnable? = null

    @Volatile
    private var gpsEnabled = false

    private val scanCallback = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            val device = result.device ?: return
            val deviceName = if (hasBleConnectPermission()) {
                try {
                    device.name
                } catch (_: SecurityException) {
                    null
                }
            } else {
                null
            }
            val name = deviceName ?: result.scanRecord?.deviceName ?: return
            val address = device.address ?: return
            discovered[address] = device
            discovered[address.uppercase()] = device
            emitEvent(
                mapOf(
                    "type" to "ble_device_found",
                    "deviceId" to address,
                    "name" to name,
                    "rssi" to result.rssi,
                ),
            )
        }
    }

    private val gattCallback = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
            if (newState == BluetoothProfile.STATE_CONNECTED && status == BluetoothGatt.GATT_SUCCESS) {
                synchronized(gattLock) {
                    activeGatt = gatt
                }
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
                    closeGattSafely(gatt)
                    handleDisconnected(gatt)
                }
            } else if (newState == BluetoothProfile.STATE_DISCONNECTED || status != BluetoothGatt.GATT_SUCCESS) {
                closeGattSafely(gatt)
                handleDisconnected(gatt)
            }
        }

        override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
            val callback: ((Boolean) -> Unit)?
            val succeeded = status == BluetoothGatt.GATT_SUCCESS
            synchronized(gattLock) {
                if (activeGatt !== gatt) {
                    return
                }
                if (succeeded) {
                    characteristics.clear()
                    for (service in gatt.services) {
                        for (ch in service.characteristics) {
                            characteristics[ch.uuid.toString().lowercase()] = ch
                        }
                    }
                }
                callback = connectCallback
                connectCallback = null
            }
            callback?.invoke(succeeded)
        }

        override fun onCharacteristicWrite(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            status: Int,
        ) {
            val ok = status == BluetoothGatt.GATT_SUCCESS
            val finished: PendingWrite?
            synchronized(gattLock) {
                finished = inFlightWrite
                inFlightWrite = null
                writeInFlight = false
                cancelWriteTimeoutLocked()
            }
            finished?.let {
                emitGattLog("TX", it.charUuid, it.bytes, "Write completed status=$status ok=$ok")
                it.onComplete?.invoke(ok)
            }
            drainWriteQueue()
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
            emitGattLog("RX", characteristic.uuid.toString(), value, "Notification received")
        }

        @Deprecated("Deprecated in API 33")
        override fun onCharacteristicChanged(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
        ) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) return
            @Suppress("DEPRECATION")
            val value = characteristic.value ?: ByteArray(0)
            emitGattLog("RX", characteristic.uuid.toString(), value, "Notification received")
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
        if (!hasBleScanPermission()) return
        val scanner = try {
            adapter?.bluetoothLeScanner
        } catch (_: SecurityException) {
            null
        } catch (_: Exception) {
            null
        } ?: return

        val filters = if (!serviceUuid.isNullOrBlank()) {
            try {
                listOf(
                    ScanFilter.Builder()
                        .setServiceUuid(ParcelUuid(UUID.fromString(serviceUuid)))
                        .build(),
                )
            } catch (_: IllegalArgumentException) {
                emptyList()
            }
        } else {
            emptyList()
        }
        val settings = ScanSettings.Builder()
            .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
            .build()
        try {
            scanner.startScan(filters, settings, scanCallback)
        } catch (_: SecurityException) {
        } catch (_: Exception) {
        }
    }

    fun stopScan() {
        if (!hasBleScanPermission()) return
        try {
            adapter?.bluetoothLeScanner?.stopScan(scanCallback)
        } catch (_: SecurityException) {
        } catch (_: Exception) {
        }
    }

    fun connect(deviceId: String, onResult: (Boolean) -> Unit) {
        if (!hasBleConnectPermission()) {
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
                adapter?.getRemoteDevice(normalizedId.uppercase())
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
        val previousReadCallback: ((ByteArray?) -> Unit)?
        val cancelledWrites: List<PendingWrite>
        synchronized(gattLock) {
            previousGatt = activeGatt
            activeGatt = null
            characteristics.clear()
            previousConnectCallback = connectCallback
            connectCallback = onResult
            previousReadCallback = readCallback
            readCallback = null
            cancelledWrites = drainPendingWritesLocked()
        }
        previousConnectCallback?.invoke(false)
        previousReadCallback?.invoke(null)
        cancelledWrites.forEach { it.onComplete?.invoke(false) }
        previousGatt?.let {
            disconnectGattSafely(it)
            closeGattSafely(it)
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
                    onResult
                } else {
                    null
                }
            }
            failedCallback?.invoke(false)
        } else {
            synchronized(gattLock) {
                if (activeGatt == null) {
                    activeGatt = gatt
                }
            }
        }
    }

    fun disconnect() {
        val gattToClose: BluetoothGatt?
        val pendingConnect: ((Boolean) -> Unit)?
        val pendingRead: ((ByteArray?) -> Unit)?
        val cancelledWrites: List<PendingWrite>
        synchronized(gattLock) {
            gattToClose = activeGatt
            activeGatt = null
            characteristics.clear()
            pendingConnect = connectCallback
            connectCallback = null
            pendingRead = readCallback
            readCallback = null
            cancelledWrites = drainPendingWritesLocked()
        }
        gattToClose?.let {
            disconnectGattSafely(it)
            closeGattSafely(it)
        }
        pendingConnect?.invoke(false)
        pendingRead?.invoke(null)
        cancelledWrites.forEach { it.onComplete?.invoke(false) }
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
            val ch = characteristics[charUuid.lowercase()]
            if (ch == null) {
                onResult?.invoke(false)
                return false
            }
            writeQueue.addLast(
                PendingWrite(
                    charUuid = charUuid,
                    characteristic = ch,
                    bytes = bytes.copyOf(),
                    onComplete = onResult,
                ),
            )
        }
        drainWriteQueue()
        return true
    }

    fun readCharacteristic(charUuid: String, onResult: (ByteArray?) -> Unit) {
        if (!hasBleConnectPermission()) {
            onResult(null)
            return
        }
        val gatt: BluetoothGatt
        val ch: BluetoothGattCharacteristic
        val previousRead: ((ByteArray?) -> Unit)?
        synchronized(gattLock) {
            gatt = activeGatt ?: run {
                onResult(null)
                return
            }
            ch = characteristics[charUuid.lowercase()] ?: run {
                onResult(null)
                return
            }
            previousRead = readCallback
            readCallback = onResult
        }
        previousRead?.invoke(null)

        val started = try {
            gatt.readCharacteristic(ch)
        } catch (_: SecurityException) {
            false
        } catch (_: Exception) {
            false
        }

        if (!started) {
            val failedRead: ((ByteArray?) -> Unit)?
            synchronized(gattLock) {
                failedRead = if (readCallback === onResult) {
                    readCallback = null
                    onResult
                } else {
                    null
                }
            }
            failedRead?.invoke(null)
        }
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
            var requestedAny = false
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
                    }
                } catch (_: SecurityException) {
                } catch (_: Exception) {
                }
            }
            if (!requestedAny) {
                gpsEnabled = false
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
                byteArrayOf(0x01, 0x00)
            }
            else -> {
                onResult?.invoke(false)
                return false
            }
        }
        return writeCharacteristic(targetUuid, payload, onResult)
    }

    private fun handleCharacteristicRead(
        characteristic: BluetoothGattCharacteristic,
        value: ByteArray?,
        status: Int,
    ) {
        emitGattLog("RX", characteristic.uuid.toString(), value ?: ByteArray(0), "Read status=$status")
        val callback: ((ByteArray?) -> Unit)?
        synchronized(gattLock) {
            callback = readCallback
            readCallback = null
        }
        callback?.invoke(value)
    }

    private fun handleDisconnected(gatt: BluetoothGatt) {
        val pendingConnect: ((Boolean) -> Unit)?
        val pendingRead: ((ByteArray?) -> Unit)?
        val cancelledWrites: List<PendingWrite>
        var shouldEmitDisconnected = false
        synchronized(gattLock) {
            if (activeGatt === gatt || activeGatt == null) {
                activeGatt = null
                characteristics.clear()
                pendingConnect = connectCallback
                connectCallback = null
                pendingRead = readCallback
                readCallback = null
                cancelledWrites = drainPendingWritesLocked()
                shouldEmitDisconnected = true
            } else {
                pendingConnect = null
                pendingRead = null
                cancelledWrites = emptyList()
            }
        }
        pendingConnect?.invoke(false)
        pendingRead?.invoke(null)
        cancelledWrites.forEach { it.onComplete?.invoke(false) }
        if (shouldEmitDisconnected) {
            emitEvent(mapOf("type" to "ble_state", "state" to "disconnected"))
        }
    }

    private fun drainWriteQueue() {
        while (true) {
            val next: PendingWrite
            val gatt: BluetoothGatt?
            synchronized(gattLock) {
                if (writeInFlight) return
                next = writeQueue.removeFirstOrNull() ?: return
                gatt = activeGatt
                if (gatt != null) {
                    writeInFlight = true
                    inFlightWrite = next
                    scheduleWriteTimeoutLocked(next)
                }
            }

            if (gatt == null) {
                next.onComplete?.invoke(false)
                continue
            }

            val started = if (!hasBleConnectPermission()) {
                false
            } else {
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                        gatt.writeCharacteristic(
                            next.characteristic,
                            next.bytes,
                            BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT,
                        ) == BluetoothGatt.GATT_SUCCESS
                    } else {
                        @Suppress("DEPRECATION")
                        next.characteristic.value = next.bytes
                        @Suppress("DEPRECATION")
                        gatt.writeCharacteristic(next.characteristic)
                    }
                } catch (_: SecurityException) {
                    false
                } catch (_: Exception) {
                    false
                }
            }

            if (started) {
                emitGattLog("TX", next.charUuid, next.bytes, "Write dispatched")
                return
            }

            val ownedByUs: Boolean
            synchronized(gattLock) {
                if (inFlightWrite === next) {
                    inFlightWrite = null
                    writeInFlight = false
                    cancelWriteTimeoutLocked()
                    ownedByUs = true
                } else {
                    ownedByUs = false
                }
            }
            if (ownedByUs) {
                emitGattLog("TX", next.charUuid, next.bytes, "Write dispatch failed")
                next.onComplete?.invoke(false)
            }
        }
    }

    private fun scheduleWriteTimeoutLocked(write: PendingWrite) {
        cancelWriteTimeoutLocked()
        val timeoutRunnable = Runnable {
            val timedOut: Boolean
            synchronized(gattLock) {
                if (inFlightWrite === write) {
                    inFlightWrite = null
                    writeInFlight = false
                    pendingWriteTimeout = null
                    timedOut = true
                } else {
                    timedOut = false
                }
            }
            if (timedOut) {
                emitGattLog("TX", write.charUuid, write.bytes, "Write timed out")
                write.onComplete?.invoke(false)
                drainWriteQueue()
            }
        }
        pendingWriteTimeout = timeoutRunnable
        mainHandler.postDelayed(timeoutRunnable, WRITE_TIMEOUT_MS)
    }

    private fun cancelWriteTimeoutLocked() {
        pendingWriteTimeout?.let { mainHandler.removeCallbacks(it) }
        pendingWriteTimeout = null
    }

    private fun drainPendingWritesLocked(): List<PendingWrite> {
        cancelWriteTimeoutLocked()
        val pending = ArrayList<PendingWrite>(writeQueue.size + 1)
        inFlightWrite?.let { pending.add(it) }
        inFlightWrite = null
        writeInFlight = false
        while (writeQueue.isNotEmpty()) {
            pending.add(writeQueue.removeFirst())
        }
        return pending
    }

    private fun disconnectGattSafely(gatt: BluetoothGatt) {
        if (!hasBleConnectPermission()) return
        try {
            gatt.disconnect()
        } catch (_: SecurityException) {
        } catch (_: Exception) {
        }
    }

    private fun closeGattSafely(gatt: BluetoothGatt) {
        try {
            gatt.close()
        } catch (_: SecurityException) {
        } catch (_: Exception) {
        }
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
        const val DEFAULT_WIFI_CONTROL_UUID = "00002003-3dd4-4255-8d62-6dc7b9bd5561"
        private const val WRITE_TIMEOUT_MS = 10_000L
    }
}
