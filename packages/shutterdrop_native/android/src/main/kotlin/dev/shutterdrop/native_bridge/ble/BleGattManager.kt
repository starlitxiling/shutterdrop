package dev.shutterdrop.native_bridge.ble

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
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.Build
import android.os.ParcelUuid
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap

@SuppressLint("MissingPermission")
class BleGattManager(
    private val context: Context,
    private val emitEvent: (Map<String, Any?>) -> Unit,
) {
    private val bluetoothManager =
        context.getSystemService(Context.BLUETOOTH_SERVICE) as? BluetoothManager
    private val adapter: BluetoothAdapter? get() = bluetoothManager?.adapter
    private val locationManager =
        context.getSystemService(Context.LOCATION_SERVICE) as? LocationManager

    private val discovered = ConcurrentHashMap<String, BluetoothDevice>()
    private val characteristics = ConcurrentHashMap<String, BluetoothGattCharacteristic>()
    private var activeGatt: BluetoothGatt? = null
    private var connectCallback: ((Boolean) -> Unit)? = null
    private var readCallback: ((ByteArray?) -> Unit)? = null
    private var gpsEnabled = false

    private val scanCallback = object : ScanCallback() {
        override fun onScanResult(callbackType: Int, result: ScanResult) {
            val device = result.device ?: return
            val name = device.name ?: result.scanRecord?.deviceName ?: return
            discovered[device.address] = device
            emitEvent(
                mapOf(
                    "type" to "ble_device_found",
                    "deviceId" to device.address,
                    "name" to name,
                    "rssi" to result.rssi,
                ),
            )
        }
    }

    private val gattCallback = object : BluetoothGattCallback() {
        override fun onConnectionStateChange(gatt: BluetoothGatt, status: Int, newState: Int) {
            if (newState == BluetoothProfile.STATE_CONNECTED) {
                activeGatt = gatt
                gatt.discoverServices()
            } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                activeGatt = null
                characteristics.clear()
                connectCallback?.invoke(false)
                connectCallback = null
                emitEvent(mapOf("type" to "ble_state", "state" to "disconnected"))
            }
        }

        override fun onServicesDiscovered(gatt: BluetoothGatt, status: Int) {
            if (status == BluetoothGatt.GATT_SUCCESS) {
                for (service in gatt.services) {
                    for (ch in service.characteristics) {
                        characteristics[ch.uuid.toString().lowercase()] = ch
                    }
                }
                connectCallback?.invoke(true)
            } else {
                connectCallback?.invoke(false)
            }
            connectCallback = null
        }

        @Deprecated("Deprecated in API 33")
        override fun onCharacteristicRead(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
            status: Int,
        ) {
            val value = if (status == BluetoothGatt.GATT_SUCCESS) characteristic.value else null
            emitGattLog("RX", characteristic.uuid.toString(), value ?: ByteArray(0), "Read status=$status")
            readCallback?.invoke(value)
            readCallback = null
        }

        override fun onCharacteristicChanged(
            gatt: BluetoothGatt,
            characteristic: BluetoothGattCharacteristic,
        ) {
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

    fun startScan(serviceUuid: String? = null) {
        val scanner = adapter?.bluetoothLeScanner ?: return
        val filters = if (!serviceUuid.isNullOrBlank()) {
            listOf(
                ScanFilter.Builder()
                    .setServiceUuid(ParcelUuid(UUID.fromString(serviceUuid)))
                    .build(),
            )
        } else {
            emptyList()
        }
        val settings = ScanSettings.Builder()
            .setScanMode(ScanSettings.SCAN_MODE_LOW_LATENCY)
            .build()
        scanner.startScan(filters, settings, scanCallback)
    }

    fun stopScan() {
        adapter?.bluetoothLeScanner?.stopScan(scanCallback)
    }

    fun connect(deviceId: String, onResult: (Boolean) -> Unit) {
        val device = discovered[deviceId] ?: run {
            onResult(false)
            return
        }
        connectCallback = onResult
        device.connectGatt(context, false, gattCallback, BluetoothDevice.TRANSPORT_LE)
    }

    fun disconnect() {
        activeGatt?.disconnect()
        activeGatt?.close()
        activeGatt = null
        characteristics.clear()
    }

    fun writeCharacteristic(charUuid: String, bytes: ByteArray): Boolean {
        val gatt = activeGatt ?: return false
        val ch = characteristics[charUuid.lowercase()] ?: return false
        val ok = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            gatt.writeCharacteristic(
                ch,
                bytes,
                BluetoothGattCharacteristic.WRITE_TYPE_DEFAULT,
            ) == BluetoothGatt.GATT_SUCCESS
        } else {
            @Suppress("DEPRECATION")
            ch.value = bytes
            @Suppress("DEPRECATION")
            gatt.writeCharacteristic(ch)
        }
        emitGattLog("TX", charUuid, bytes, "Write ok=$ok")
        return ok
    }

    fun readCharacteristic(charUuid: String, onResult: (ByteArray?) -> Unit) {
        val gatt = activeGatt ?: run {
            onResult(null)
            return
        }
        val ch = characteristics[charUuid.lowercase()] ?: run {
            onResult(null)
            return
        }
        readCallback = onResult
        if (!gatt.readCharacteristic(ch)) {
            readCallback = null
            onResult(null)
        }
    }

    fun setGpsSyncEnabled(enabled: Boolean) {
        gpsEnabled = enabled
        val lm = locationManager ?: return
        if (enabled) {
            try {
                lm.requestLocationUpdates(
                    LocationManager.GPS_PROVIDER,
                    5000L,
                    5f,
                    locationListener,
                )
            } catch (_: Exception) {
            }
        } else {
            lm.removeUpdates(locationListener)
        }
    }

    fun triggerWifiWakeup(characteristicUuid: String? = null): Boolean {
        val targetUuid = characteristicUuid ?: DEFAULT_WIFI_CONTROL_UUID
        val payload = byteArrayOf(0x01, 0x00)
        return writeCharacteristic(targetUuid, payload)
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
    }
}
