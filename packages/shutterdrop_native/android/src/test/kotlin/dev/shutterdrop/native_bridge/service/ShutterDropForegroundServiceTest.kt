package dev.shutterdrop.native_bridge.service

import android.content.pm.ServiceInfo
import android.os.Build
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertTrue
import org.junit.Test

class ShutterDropForegroundServiceTest {

    @Test
    fun transferringSpecUsesTransferChannelDeterminateProgressAndShortActions() {
        val spec = ShutterDropForegroundService.buildSpec(
            mode = ShutterDropForegroundService.MODE_TRANSFERRING,
            title = "正在导入 4/12 张 · Nikon Z5",
            text = "DSC_0423.NEF · 12.4 MB/s · 剩余约 1 分钟",
            subText = "38%",
            progress = 38,
            maxProgress = 100,
        )

        assertEquals(ShutterDropForegroundService.CHANNEL_TRANSFER_ID, spec.channelId)
        assertTrue(spec.ongoing)
        assertEquals(38, spec.progress)
        assertEquals(100, spec.maxProgress)
        assertEquals("38%", spec.subText)
        assertEquals(ShutterDropForegroundService.SERVICE_ACTION_OPEN_PROGRESS, spec.bodyActionId)
        assertEquals(listOf("取消导入", "查看进度"), spec.actions.map { it.label })
        assertTrue(spec.actions.all { it.label.length <= 4 })
        assertFalse(spec.actions[0].opensApp)
        assertTrue(spec.actions[1].opensApp)
    }

    @Test
    fun connectedIdleSpecUsesConnectionChannelBigTextAndDisconnectSleepActions() {
        val spec = ShutterDropForegroundService.buildSpec(
            mode = ShutterDropForegroundService.MODE_CONNECTED_IDLE,
            title = "已连接 Nikon Z5 · 待命中",
            text = "手机 Wi-Fi 正连着相机，上网暂时走移动数据",
        )

        assertEquals(ShutterDropForegroundService.CHANNEL_CONNECTION_ID, spec.channelId)
        assertTrue(spec.ongoing)
        assertNotNull(spec.bigText)
        assertTrue(spec.bigText!!.contains("常用 Wi-Fi"))
        assertEquals(listOf("断开连接", "休眠相机"), spec.actions.map { it.label })
        assertTrue(spec.actions.all { it.label.length <= 4 })
    }

    @Test
    fun completedInterruptedAndGuestDropSpecsMatchSpec() {
        val completed = ShutterDropForegroundService.buildSpec(
            mode = ShutterDropForegroundService.MODE_COMPLETED,
            title = "12 张照片已存入相册",
            text = "来自 Nikon Z5 · 共 260 MB",
        )
        assertFalse(completed.ongoing)
        assertEquals(listOf("查看照片"), completed.actions.map { it.label })
        assertTrue(completed.actions[0].opensApp)

        val interrupted = ShutterDropForegroundService.buildInterruptedOnSwipeSpec(
            completedCount = 4,
            totalCount = 12,
        )
        assertFalse(interrupted.ongoing)
        assertEquals("导入中断 · 已完成 4/12 张", interrupted.title)
        assertEquals("相机 Wi-Fi 已断开，回到 App 可继续", interrupted.text)
        assertEquals(listOf("继续导入"), interrupted.actions.map { it.label })
        assertTrue(interrupted.actions[0].opensApp)

        val guestDrop = ShutterDropForegroundService.buildSpec(
            mode = ShutterDropForegroundService.MODE_GUEST_DROP,
            title = "送图进行中 · 已保存 2 次",
            text = "离线热点直传 · 23:10 后失效",
        )
        assertTrue(guestDrop.ongoing)
        assertEquals(listOf("结束送图"), guestDrop.actions.map { it.label })
        assertFalse(guestDrop.actions[0].opensApp)
    }

    @Test
    fun transferringProgressClampsOutOfRangeValues() {
        val clampedHigh = ShutterDropForegroundService.buildSpec(
            mode = ShutterDropForegroundService.MODE_TRANSFERRING,
            title = "正在导入",
            text = "test",
            progress = 180,
            maxProgress = 100,
        )
        assertEquals(100, clampedHigh.progress)

        val clampedLow = ShutterDropForegroundService.buildSpec(
            mode = ShutterDropForegroundService.MODE_TRANSFERRING,
            title = "正在导入",
            text = "test",
            progress = -15,
            maxProgress = 0,
        )
        assertEquals(0, clampedLow.progress)
        assertEquals(1, clampedLow.maxProgress)
    }

    @Test
    fun transferWakeAndWifiLocksHoldOnlyDuringActiveTransferMode() {
        assertTrue(
            ShutterDropForegroundService.shouldHoldTransferLocks(
                ShutterDropForegroundService.MODE_TRANSFERRING,
            ),
        )
        assertFalse(
            ShutterDropForegroundService.shouldHoldTransferLocks(
                ShutterDropForegroundService.MODE_CONNECTED_IDLE,
            ),
        )
        assertFalse(
            ShutterDropForegroundService.shouldHoldTransferLocks(
                ShutterDropForegroundService.MODE_COMPLETED,
            ),
        )
        assertFalse(
            ShutterDropForegroundService.shouldHoldTransferLocks(
                ShutterDropForegroundService.MODE_INTERRUPTED,
            ),
        )
        assertFalse(
            ShutterDropForegroundService.shouldHoldTransferLocks(
                ShutterDropForegroundService.MODE_GUEST_DROP,
            ),
        )
    }

    @Test
    fun wifiLockHoldsDuringBothActiveTransferAndConnectedIdleBrowsing() {
        assertTrue(
            ShutterDropForegroundService.shouldHoldWifiLock(
                ShutterDropForegroundService.MODE_TRANSFERRING,
            ),
        )
        assertTrue(
            ShutterDropForegroundService.shouldHoldWifiLock(
                ShutterDropForegroundService.MODE_CONNECTED_IDLE,
            ),
        )
        assertFalse(
            ShutterDropForegroundService.shouldHoldWifiLock(
                ShutterDropForegroundService.MODE_COMPLETED,
            ),
        )
        assertFalse(
            ShutterDropForegroundService.shouldHoldWifiLock(
                ShutterDropForegroundService.MODE_INTERRUPTED,
            ),
        )
        assertFalse(
            ShutterDropForegroundService.shouldHoldWifiLock(
                ShutterDropForegroundService.MODE_GUEST_DROP,
            ),
        )
    }

    @Test
    fun connectedIdleRespectsCallerProvidedBleGpsBigText() {
        val customBigText = "蓝牙正在同步手机位置给相机（不占用手机 Wi-Fi 上网）"
        val spec = ShutterDropForegroundService.buildSpec(
            mode = ShutterDropForegroundService.MODE_CONNECTED_IDLE,
            title = "蓝牙位置同步中 · Nikon Z 5",
            text = "已同步 GPS 坐标",
            bigText = customBigText,
        )
        assertEquals(customBigText, spec.bigText)
        assertFalse(spec.bigText!!.contains("常用 Wi-Fi"))
    }

    @Test
    fun api34PlusOmitsDataSyncOutsideTransferWhenConnectedDeviceOrLocationActive() {
        // Transferring includes DATA_SYNC alongside CONNECTED_DEVICE.
        val transferringType = ShutterDropForegroundService.computeForegroundServiceType(
            sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE,
            mode = ShutterDropForegroundService.MODE_TRANSFERRING,
            hasConnectedDevicePermission = true,
            includeLocation = false,
            hasLocationPermission = false,
        )
        assertTrue((transferringType and ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC) != 0)
        assertTrue((transferringType and ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE) != 0)

        // Connected idle with CONNECTED_DEVICE must NOT include DATA_SYNC.
        val idleConnectedType = ShutterDropForegroundService.computeForegroundServiceType(
            sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE,
            mode = ShutterDropForegroundService.MODE_CONNECTED_IDLE,
            hasConnectedDevicePermission = true,
            includeLocation = false,
            hasLocationPermission = false,
        )
        assertEquals(0, idleConnectedType and ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        assertTrue((idleConnectedType and ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE) != 0)

        // BLE GPS idle with LOCATION + CONNECTED_DEVICE must NOT include DATA_SYNC.
        val bleGpsType = ShutterDropForegroundService.computeForegroundServiceType(
            sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE,
            mode = ShutterDropForegroundService.MODE_CONNECTED_IDLE,
            hasConnectedDevicePermission = true,
            includeLocation = true,
            hasLocationPermission = true,
        )
        assertEquals(0, bleGpsType and ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        assertTrue((bleGpsType and ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION) != 0)
        assertTrue((bleGpsType and ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE) != 0)

        // BLE GPS idle with LOCATION only (no CONNECTED_DEVICE) must NOT include DATA_SYNC.
        val locOnlyType = ShutterDropForegroundService.computeForegroundServiceType(
            sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE,
            mode = ShutterDropForegroundService.MODE_CONNECTED_IDLE,
            hasConnectedDevicePermission = false,
            includeLocation = true,
            hasLocationPermission = true,
        )
        assertEquals(0, locOnlyType and ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC)
        assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION, locOnlyType)

        // Fallback when neither CONNECTED_DEVICE nor LOCATION is permitted still falls back to DATA_SYNC.
        val fallbackType = ShutterDropForegroundService.computeForegroundServiceType(
            sdkInt = Build.VERSION_CODES.UPSIDE_DOWN_CAKE,
            mode = ShutterDropForegroundService.MODE_CONNECTED_IDLE,
            hasConnectedDevicePermission = false,
            includeLocation = false,
            hasLocationPermission = false,
        )
        assertEquals(ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC, fallbackType)
    }
}
