package dev.shutterdrop.native_bridge.ble

import android.bluetooth.BluetoothGattCharacteristic
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

class BleGattManagerTest {

    @Test
    fun `classicNamesMatch normalizes underscores spaces hyphens and case`() {
        assertTrue(
            BleGattManager.classicNamesMatch(
                candidate = "Z_5_8002847",
                targetA = "Z 5_8002847",
                targetB = null,
            ),
        )
        assertTrue(
            BleGattManager.classicNamesMatch(
                candidate = "Z5_8002847",
                targetA = "Z_5_8002847",
                targetB = null,
            ),
        )
        assertTrue(
            BleGattManager.classicNamesMatch(
                candidate = "z 5-8002847",
                targetA = "Nikon Camera",
                targetB = "Z_5_8002847",
            ),
        )
        assertTrue(
            BleGattManager.classicNamesMatch(
                candidate = "NIKON Z_5_8002847",
                targetA = "Z 5_8002847",
                targetB = null,
            ),
        )
    }

    @Test
    fun `classicNamesMatch rejects unrelated or blank device names`() {
        assertFalse(
            BleGattManager.classicNamesMatch(
                candidate = "WH-1000XM5",
                targetA = "Z 5_8002847",
                targetB = "Z_5_8002847",
            ),
        )
        assertFalse(
            BleGattManager.classicNamesMatch(
                candidate = "Z_6_8002847",
                targetA = "Z 5_8002847",
                targetB = "Z_5_8002847",
            ),
        )
        assertFalse(
            BleGattManager.classicNamesMatch(
                candidate = "Z_5_9999999",
                targetA = "Z 5_8002847",
                targetB = "Z_5_8002847",
            ),
        )
        assertFalse(
            BleGattManager.classicNamesMatch(
                candidate = "Z5",
                targetA = "Z_5_8002847",
                targetB = null,
            ),
        )
        assertFalse(
            BleGattManager.classicNamesMatch(
                candidate = null,
                targetA = "Z_5_8002847",
                targetB = null,
            ),
        )
        assertFalse(
            BleGattManager.classicNamesMatch(
                candidate = "Z_5_8002847",
                targetA = " ",
                targetB = null,
            ),
        )
    }

    @Test
    fun `isGenericCameraLabel detects placeholder brand names only`() {
        assertTrue(BleGattManager.isGenericCameraLabel("Nikon Camera"))
        assertTrue(BleGattManager.isGenericCameraLabel(" sony camera "))
        assertTrue(BleGattManager.isGenericCameraLabel("Canon Camera"))
        assertFalse(BleGattManager.isGenericCameraLabel("Z_5_8002847"))
        assertFalse(BleGattManager.isGenericCameraLabel("NIKON Z 5"))
        assertFalse(BleGattManager.isGenericCameraLabel(null))
    }

    @Test
    fun `resolveCccdEnableValue uses characteristic properties when unambiguous and falls back to preferIndication`() {
        val indicateOnly = BluetoothGattCharacteristic.PROPERTY_INDICATE
        val notifyOnly = BluetoothGattCharacteristic.PROPERTY_NOTIFY
        val both = indicateOnly or notifyOnly
        val expectedIndicate = byteArrayOf(0x02, 0x00)
        val expectedNotify = byteArrayOf(0x01, 0x00)

        assertArrayEquals(
            expectedIndicate,
            BleGattManager.resolveCccdEnableValue(indicateOnly, preferIndication = false),
        )
        assertArrayEquals(
            expectedIndicate,
            BleGattManager.resolveCccdEnableValue(indicateOnly, preferIndication = true),
        )

        assertArrayEquals(
            expectedNotify,
            BleGattManager.resolveCccdEnableValue(notifyOnly, preferIndication = true),
        )
        assertArrayEquals(
            expectedNotify,
            BleGattManager.resolveCccdEnableValue(notifyOnly, preferIndication = false),
        )

        assertArrayEquals(
            expectedIndicate,
            BleGattManager.resolveCccdEnableValue(both, preferIndication = true),
        )
        assertArrayEquals(
            expectedNotify,
            BleGattManager.resolveCccdEnableValue(both, preferIndication = false),
        )

        assertArrayEquals(
            expectedIndicate,
            BleGattManager.resolveCccdEnableValue(0, preferIndication = true),
        )
        assertArrayEquals(
            expectedNotify,
            BleGattManager.resolveCccdEnableValue(0, preferIndication = false),
        )
    }

    @Test
    fun `fallbackCameraNameForServiceUuids recognizes Nikon Canon and Sony pairing services`() {
        assertEquals(
            "Nikon Camera",
            BleGattManager.fallbackCameraNameForServiceUuids(
                listOf("0000DE00-3DD4-4255-8D62-6DC7B9BD5561"),
            ),
        )
        assertEquals(
            "Canon Camera",
            BleGattManager.fallbackCameraNameForServiceUuids(
                listOf("00010000-0000-1000-0000-d8492fffa821"),
            ),
        )
        assertEquals(
            "Sony Camera",
            BleGattManager.fallbackCameraNameForServiceUuids(
                listOf("8000ff00-ff00-ffff-ffff-ffffffffffff"),
            ),
        )
        assertEquals(
            "Sony Camera",
            BleGattManager.fallbackCameraNameForServiceUuids(
                listOf("8000cc00-cc00-ffff-ffff-ffffffffffff"),
            ),
        )
        assertNull(
            BleGattManager.fallbackCameraNameForServiceUuids(
                listOf("0000180f-0000-1000-8000-00805f9b34fb"),
            ),
        )
    }

    @Test
    fun `describeGattStatus formats timeout 147 and deep-sleep error codes cleanly`() {
        assertEquals("GATT_CONNECTION_TIMEOUT(147)", BleGattManager.describeGattStatus(147))
        assertEquals("GATT_INTERNAL_ERROR(129)", BleGattManager.describeGattStatus(129))
        assertEquals("GATT_REMOTE_USER_TERMINATED(19)", BleGattManager.describeGattStatus(19))
        assertEquals("GATT_CONN_TIMEOUT(8)", BleGattManager.describeGattStatus(8))
        assertEquals(
            "SCAN_FAILED_SCANNING_TOO_FREQUENTLY(6)",
            BleGattManager.describeScanError(6),
        )
    }

    @Test
    fun `shouldRetryCccdStatus retries GATT 0x81 up to limit and skips other statuses`() {
        assertTrue(BleGattManager.shouldRetryCccdStatus(0x81, 0))
        assertTrue(
            BleGattManager.shouldRetryCccdStatus(
                129,
                BleGattManager.MAX_CCCD_INTERNAL_ERROR_RETRIES - 1,
            ),
        )
        assertFalse(
            BleGattManager.shouldRetryCccdStatus(
                129,
                BleGattManager.MAX_CCCD_INTERNAL_ERROR_RETRIES,
            ),
        )
        assertFalse(BleGattManager.shouldRetryCccdStatus(0, 0))
        assertFalse(BleGattManager.shouldRetryCccdStatus(133, 0))
        assertFalse(BleGattManager.shouldRetryCccdStatus(5, 0))
    }

    @Test
    fun `hasRequiredService validates non-empty discovered service and rejects stale cache`() {
        val lss = BleGattManager.NIKON_SMART_DEVICE_SERVICE_UUID
        assertTrue(BleGattManager.hasRequiredService(null, emptyMap()))
        assertTrue(BleGattManager.hasRequiredService(" ", emptyMap()))
        assertTrue(BleGattManager.hasRequiredService(lss.uppercase(), mapOf(lss to 12)))
        assertFalse(BleGattManager.hasRequiredService(lss, emptyMap()))
        assertFalse(BleGattManager.hasRequiredService(lss, mapOf(lss to 0)))
        assertFalse(
            BleGattManager.hasRequiredService(
                lss,
                mapOf("00001800-0000-1000-8000-00805f9b34fb" to 3),
            ),
        )
    }

    @Test
    fun `computeScanThrottleDelayMs enforces 5 scans per 30s sliding window`() {
        assertEquals(0L, BleGattManager.computeScanThrottleDelayMs(emptyList(), nowMs = 50_000L))
        assertEquals(
            0L,
            BleGattManager.computeScanThrottleDelayMs(
                listOf(40_000L, 42_000L, 44_000L, 46_000L),
                nowMs = 50_000L,
            ),
        )
        // 5 active scans within 30s -> must wait until oldest (40_000) exits window (+100ms guard)
        assertEquals(
            20_100L,
            BleGattManager.computeScanThrottleDelayMs(
                listOf(40_000L, 42_000L, 44_000L, 46_000L, 48_000L),
                nowMs = 50_000L,
            ),
        )
        // Oldest scan >30s ago is ignored -> only 4 active scans -> no delay
        assertEquals(
            0L,
            BleGattManager.computeScanThrottleDelayMs(
                listOf(10_000L, 42_000L, 44_000L, 46_000L, 48_000L),
                nowMs = 50_000L,
            ),
        )
    }
}
