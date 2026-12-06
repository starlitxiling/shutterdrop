package dev.shutterdrop.native_bridge.ble

import android.bluetooth.BluetoothGattCharacteristic
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertFalse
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
}
