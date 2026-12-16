package dev.shutterdrop.native_bridge.service

import android.Manifest
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.net.wifi.WifiManager
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import androidx.core.app.NotificationCompat
import androidx.core.app.ServiceCompat
import androidx.core.content.ContextCompat
import dev.shutterdrop.native_bridge.R

data class NotificationActionSpec(
    val label: String,
    val actionId: String,
    val opensApp: Boolean,
)

data class ForegroundNotificationSpec(
    val mode: String,
    val channelId: String,
    val title: String,
    val text: String,
    val bigText: String? = null,
    val subText: String? = null,
    val progress: Int? = null,
    val maxProgress: Int? = null,
    val ongoing: Boolean,
    val bodyActionId: String? = null,
    val actions: List<NotificationActionSpec> = emptyList(),
)

data class TaskRemovedContext(
    val wasTransferring: Boolean,
    val wasConnected: Boolean,
    val autoSleepOnClose: Boolean,
    val completedCount: Int,
    val totalCount: Int,
    val cameraModel: String,
)

class ShutterDropForegroundService : Service() {

    private val mainHandler = Handler(Looper.getMainLooper())
    private var transferWakeLock: PowerManager.WakeLock? = null
    private var transferWifiLock: WifiManager.WifiLock? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent == null) {
            stopSelf()
            return START_NOT_STICKY
        }

        if (intent.action == ACTION_SERVICE_BUTTON) {
            val buttonAction = intent.getStringExtra(EXTRA_SERVICE_ACTION) ?: return START_NOT_STICKY
            dispatchServiceAction(buttonAction)
            return START_NOT_STICKY
        }

        if (intent.action == ACTION_STOP_SERVICE) {
            val cancelAlerts = intent.getBooleanExtra(EXTRA_CANCEL_ALERTS, false)
            releaseTransferLocks()
            clearActiveState()
            stopForegroundCompat()
            if (cancelAlerts) {
                cancelAlertNotification(this)
            }
            stopSelf()
            return START_NOT_STICKY
        }

        val mode = intent.getStringExtra(EXTRA_MODE) ?: MODE_CONNECTED_IDLE
        val title = intent.getStringExtra(EXTRA_TITLE) ?: "ShutterDrop"
        val text = intent.getStringExtra(EXTRA_TEXT) ?: "相机连接保持中"
        val bigText = intent.getStringExtra(EXTRA_BIG_TEXT)
        val subText = intent.getStringExtra(EXTRA_SUB_TEXT)
        val hasProgress = intent.hasExtra(EXTRA_PROGRESS)
        val progress = if (hasProgress) intent.getIntExtra(EXTRA_PROGRESS, 0) else null
        val maxProgress = if (intent.hasExtra(EXTRA_MAX_PROGRESS)) {
            intent.getIntExtra(EXTRA_MAX_PROGRESS, 100)
        } else {
            100
        }

        val cameraModel = intent.getStringExtra(EXTRA_CAMERA_MODEL)
        if (!cameraModel.isNullOrBlank()) {
            activeCameraModel = cameraModel
        }
        if (intent.hasExtra(EXTRA_COMPLETED_COUNT)) {
            activeCompletedCount = intent.getIntExtra(EXTRA_COMPLETED_COUNT, 0)
        }
        if (intent.hasExtra(EXTRA_TOTAL_COUNT)) {
            activeTotalCount = intent.getIntExtra(EXTRA_TOTAL_COUNT, 0)
        }
        if (intent.hasExtra(EXTRA_AUTO_SLEEP_ON_CLOSE)) {
            autoSleepOnClose = intent.getBooleanExtra(EXTRA_AUTO_SLEEP_ON_CLOSE, true)
        }
        val sleepUuid = intent.getStringExtra(EXTRA_SLEEP_CHAR_UUID)
        if (!sleepUuid.isNullOrBlank()) {
            sleepCharacteristicUuid = sleepUuid
        }
        val sleepBytes = intent.getByteArrayExtra(EXTRA_SLEEP_PAYLOAD)
        if (sleepBytes != null && sleepBytes.isNotEmpty()) {
            sleepPayloadBytes = sleepBytes
        }

        ensureChannels(this)
        val spec = buildSpec(
            mode = mode,
            title = title,
            text = text,
            bigText = bigText,
            subText = subText,
            progress = progress,
            maxProgress = maxProgress,
        )

        if (!spec.ongoing) {
            releaseTransferLocks()
            clearActiveState()
            stopForegroundCompat()
            postDismissibleNotification(this, spec)
            stopSelf()
            return START_NOT_STICKY
        }

        activeMode = mode
        if (shouldHoldTransferLocks(mode)) {
            acquireWakeLock()
        } else {
            releaseWakeLock()
        }
        if (shouldHoldWifiLock(mode)) {
            acquireWifiLock()
        } else {
            releaseWifiLock()
        }
        val includeLocation = intent.getBooleanExtra(EXTRA_INCLUDE_LOCATION, false)
        val notification = buildNotification(this, spec)
        startForegroundSafely(notification, mode = mode, includeLocation = includeLocation)
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        val wasTransferring = activeMode == MODE_TRANSFERRING
        val wasConnected = wasTransferring || activeMode == MODE_CONNECTED_IDLE
        val shouldAutoSleep = readPersistedAutoSleep(this)
        val completed = activeCompletedCount
        val total = activeTotalCount
        val model = activeCameraModel

        if (wasTransferring && total > 0) {
            ensureChannels(this)
            val interruptedSpec = buildInterruptedOnSwipeSpec(
                completedCount = completed,
                totalCount = total,
            )
            postDismissibleNotification(this, interruptedSpec)
        }

        val ctx = TaskRemovedContext(
            wasTransferring = wasTransferring,
            wasConnected = wasConnected,
            autoSleepOnClose = shouldAutoSleep,
            completedCount = completed,
            totalCount = total,
            cameraModel = model,
        )
        val dispatchedSleep = try {
            taskRemovedHandler?.invoke(ctx) == true
        } catch (_: Exception) {
            false
        }

        releaseTransferLocks()
        clearActiveState()
        stopForegroundCompat()
        if (dispatchedSleep) {
            // Brief window so Android flushes the queued BLE GATT sleep packet
            // before stopping the service.
            mainHandler.postDelayed({ stopSelf() }, 180L)
        } else {
            stopSelf()
        }
        super.onTaskRemoved(rootIntent)
    }

    override fun onTimeout(startId: Int, fgsType: Int) {
        // Android 15 (API 35+) enforces time limits on dataSync FGS; stop cleanly instead of
        // letting the system raise ForegroundServiceDidNotStopInTimeException.
        releaseTransferLocks()
        clearActiveState()
        stopForegroundCompat()
        stopSelf()
    }

    override fun onDestroy() {
        releaseTransferLocks()
        mainHandler.removeCallbacksAndMessages(null)
        super.onDestroy()
    }

    private fun acquireWakeLock() {
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
            if (pm != null) {
                val wl = transferWakeLock ?: pm.newWakeLock(
                    PowerManager.PARTIAL_WAKE_LOCK,
                    "ShutterDrop:TransferWakeLock",
                ).apply {
                    setReferenceCounted(false)
                    transferWakeLock = this
                }
                wl.acquire(TRANSFER_LOCK_TIMEOUT_MS)
            }
        } catch (_: Exception) {
            // Best-effort wake lock; transfer still proceeds if OEM restricts it.
        }
    }

    @Suppress("DEPRECATION")
    private fun acquireWifiLock() {
        try {
            val wm = applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            if (wm != null) {
                val lockMode = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                    WifiManager.WIFI_MODE_FULL_LOW_LATENCY
                } else {
                    WifiManager.WIFI_MODE_FULL_HIGH_PERF
                }
                val wifiLock = transferWifiLock ?: wm.createWifiLock(
                    lockMode,
                    "ShutterDrop:TransferWifiLock",
                ).apply {
                    setReferenceCounted(false)
                    transferWifiLock = this
                }
                if (!wifiLock.isHeld) {
                    wifiLock.acquire()
                }
            }
        } catch (_: Exception) {
            // Best-effort Wi-Fi lock.
        }
    }

    private fun releaseWakeLock() {
        try {
            transferWakeLock?.let { wl ->
                if (wl.isHeld) wl.release()
            }
        } catch (_: Exception) {
        }
        transferWakeLock = null
    }

    private fun releaseWifiLock() {
        try {
            transferWifiLock?.let { wl ->
                if (wl.isHeld) wl.release()
            }
        } catch (_: Exception) {
        }
        transferWifiLock = null
    }

    private fun releaseTransferLocks() {
        releaseWakeLock()
        releaseWifiLock()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    private fun startForegroundSafely(
        notification: Notification,
        mode: String = MODE_TRANSFERRING,
        includeLocation: Boolean = false,
    ) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val serviceType = resolveSafeForegroundServiceType(
                this,
                mode = mode,
                includeLocation = includeLocation,
            )
            try {
                ServiceCompat.startForeground(
                    this,
                    ONGOING_NOTIFICATION_ID,
                    notification,
                    serviceType,
                )
                return
            } catch (_: Exception) {
                // Retry with pure dataSync type below if device policy rejects combined type.
            }
            try {
                ServiceCompat.startForeground(
                    this,
                    ONGOING_NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC,
                )
                return
            } catch (_: Exception) {
                // Fall back to regular notification below without crashing.
            }
        }
        try {
            startForeground(ONGOING_NOTIFICATION_ID, notification)
        } catch (_: Exception) {
            notifySafely(this, ONGOING_NOTIFICATION_ID, notification)
        }
    }

    private fun stopForegroundCompat() {
        try {
            ServiceCompat.stopForeground(this, ServiceCompat.STOP_FOREGROUND_REMOVE)
        } catch (_: Exception) {
            // Ignore when service was never promoted to foreground.
        }
        try {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
            nm?.cancel(ONGOING_NOTIFICATION_ID)
        } catch (_: Exception) {
        }
    }

    private fun dispatchServiceAction(action: String) {
        try {
            actionListener?.invoke(action)
        } catch (_: Exception) {
        }
    }

    companion object {
        const val CHANNEL_TRANSFER_ID = "shutterdrop_transfer_channel"
        const val CHANNEL_CONNECTION_ID = "shutterdrop_connection_channel"
        const val ONGOING_NOTIFICATION_ID = 2920
        const val ALERT_NOTIFICATION_ID = 2921
        const val ACCENT_COLOR = 0xFFF4A23A.toInt()

        const val MODE_TRANSFERRING = "transferring"
        const val MODE_CONNECTED_IDLE = "connected_idle"
        const val MODE_GUEST_DROP = "guest_drop"
        const val MODE_COMPLETED = "completed"
        const val MODE_INTERRUPTED = "interrupted"

        const val ACTION_SERVICE_BUTTON = "dev.shutterdrop.action.SERVICE_BUTTON"
        const val ACTION_STOP_SERVICE = "dev.shutterdrop.action.STOP_SERVICE"

        const val SERVICE_ACTION_CANCEL_TRANSFER = "cancel_transfer"
        const val SERVICE_ACTION_OPEN_PROGRESS = "open_progress"
        const val SERVICE_ACTION_DISCONNECT_CAMERA = "disconnect_camera"
        const val SERVICE_ACTION_SLEEP_CAMERA = "sleep_camera"
        const val SERVICE_ACTION_OPEN_GALLERY = "open_gallery"
        const val SERVICE_ACTION_RESUME_TRANSFER = "resume_transfer"
        const val SERVICE_ACTION_OPEN_GUEST_DROP = "open_guest_drop"
        const val SERVICE_ACTION_STOP_GUEST_DROP = "stop_guest_drop"

        const val EXTRA_MODE = "mode"
        const val EXTRA_TITLE = "title"
        const val EXTRA_TEXT = "text"
        const val EXTRA_BIG_TEXT = "big_text"
        const val EXTRA_SUB_TEXT = "sub_text"
        const val EXTRA_PROGRESS = "progress"
        const val EXTRA_MAX_PROGRESS = "max_progress"
        const val EXTRA_CAMERA_MODEL = "camera_model"
        const val EXTRA_COMPLETED_COUNT = "completed_count"
        const val EXTRA_TOTAL_COUNT = "total_count"
        const val EXTRA_AUTO_SLEEP_ON_CLOSE = "auto_sleep_on_close"
        const val EXTRA_SLEEP_CHAR_UUID = "sleep_char_uuid"
        const val EXTRA_SLEEP_PAYLOAD = "sleep_payload"
        const val EXTRA_SERVICE_ACTION = "shutterdrop_service_action"
        const val EXTRA_CANCEL_ALERTS = "cancel_alerts"
        const val EXTRA_INCLUDE_LOCATION = "include_location"

        private const val PREFS_NAME = "shutterdrop_prefs"
        const val PREF_AUTO_SLEEP_ON_CLOSE = "auto_sleep_on_close"
        private const val TRANSFER_LOCK_TIMEOUT_MS = 30 * 60 * 1000L

        internal fun shouldHoldTransferLocks(mode: String): Boolean {
            return mode == MODE_TRANSFERRING
        }

        internal fun shouldHoldWifiLock(mode: String): Boolean {
            return mode == MODE_TRANSFERRING || mode == MODE_CONNECTED_IDLE
        }

        @Volatile
        var actionListener: ((String) -> Unit)? = null

        @Volatile
        var taskRemovedHandler: ((TaskRemovedContext) -> Boolean)? = null

        @Volatile
        var activeMode: String? = null

        @Volatile
        var activeCameraModel: String = ""

        @Volatile
        var activeCompletedCount: Int = 0

        @Volatile
        var activeTotalCount: Int = 0

        @Volatile
        var autoSleepOnClose: Boolean = true

        @Volatile
        var sleepCharacteristicUuid: String = ""

        @Volatile
        var sleepPayloadBytes: ByteArray = ByteArray(0)

        fun clearActiveState() {
            activeMode = null
            activeCompletedCount = 0
            activeTotalCount = 0
        }

        fun readPersistedAutoSleep(context: Context): Boolean {
            return try {
                val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                prefs.getBoolean(PREF_AUTO_SLEEP_ON_CLOSE, true)
            } catch (_: Exception) {
                autoSleepOnClose
            }
        }

        fun savePersistedAutoSleep(context: Context, enabled: Boolean) {
            autoSleepOnClose = enabled
            try {
                context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                    .edit()
                    .putBoolean(PREF_AUTO_SLEEP_ON_CLOSE, enabled)
                    .apply()
            } catch (_: Exception) {
            }
        }

        internal fun buildSpec(
            mode: String,
            title: String,
            text: String,
            bigText: String? = null,
            subText: String? = null,
            progress: Int? = null,
            maxProgress: Int? = null,
        ): ForegroundNotificationSpec {
            return when (mode) {
                MODE_TRANSFERRING -> {
                    val safeMax = (maxProgress ?: 100).coerceAtLeast(1)
                    val safeProgress = (progress ?: 0).coerceIn(0, safeMax)
                    ForegroundNotificationSpec(
                        mode = MODE_TRANSFERRING,
                        channelId = CHANNEL_TRANSFER_ID,
                        title = title,
                        text = text,
                        subText = subText,
                        progress = safeProgress,
                        maxProgress = safeMax,
                        ongoing = true,
                        bodyActionId = SERVICE_ACTION_OPEN_PROGRESS,
                        actions = listOf(
                            NotificationActionSpec(
                                label = "取消导入",
                                actionId = SERVICE_ACTION_CANCEL_TRANSFER,
                                opensApp = false,
                            ),
                            NotificationActionSpec(
                                label = "查看进度",
                                actionId = SERVICE_ACTION_OPEN_PROGRESS,
                                opensApp = true,
                            ),
                        ),
                    )
                }

                MODE_CONNECTED_IDLE -> ForegroundNotificationSpec(
                    mode = MODE_CONNECTED_IDLE,
                    channelId = CHANNEL_CONNECTION_ID,
                    title = title,
                    text = text,
                    bigText = bigText?.takeIf { it.isNotBlank() }
                        ?: "手机 Wi-Fi 正连着相机，上网暂时走移动数据\n断开后手机会自动连回常用 Wi-Fi。暂时不传照片时建议断开，省电也省流量。",
                    ongoing = true,
                    bodyActionId = null,
                    actions = listOf(
                        NotificationActionSpec(
                            label = "断开连接",
                            actionId = SERVICE_ACTION_DISCONNECT_CAMERA,
                            opensApp = false,
                        ),
                        NotificationActionSpec(
                            label = "休眠相机",
                            actionId = SERVICE_ACTION_SLEEP_CAMERA,
                            opensApp = false,
                        ),
                    ),
                )

                MODE_GUEST_DROP -> ForegroundNotificationSpec(
                    mode = MODE_GUEST_DROP,
                    channelId = CHANNEL_TRANSFER_ID,
                    title = title,
                    text = text,
                    ongoing = true,
                    bodyActionId = SERVICE_ACTION_OPEN_GUEST_DROP,
                    actions = listOf(
                        NotificationActionSpec(
                            label = "结束送图",
                            actionId = SERVICE_ACTION_STOP_GUEST_DROP,
                            opensApp = false,
                        ),
                    ),
                )

                MODE_COMPLETED -> ForegroundNotificationSpec(
                    mode = MODE_COMPLETED,
                    channelId = CHANNEL_TRANSFER_ID,
                    title = title,
                    text = text,
                    ongoing = false,
                    bodyActionId = SERVICE_ACTION_OPEN_GALLERY,
                    actions = listOf(
                        NotificationActionSpec(
                            label = "查看照片",
                            actionId = SERVICE_ACTION_OPEN_GALLERY,
                            opensApp = true,
                        ),
                    ),
                )

                MODE_INTERRUPTED -> ForegroundNotificationSpec(
                    mode = MODE_INTERRUPTED,
                    channelId = CHANNEL_TRANSFER_ID,
                    title = title,
                    text = text,
                    ongoing = false,
                    bodyActionId = SERVICE_ACTION_RESUME_TRANSFER,
                    actions = listOf(
                        NotificationActionSpec(
                            label = "继续导入",
                            actionId = SERVICE_ACTION_RESUME_TRANSFER,
                            opensApp = true,
                        ),
                    ),
                )

                else -> ForegroundNotificationSpec(
                    mode = MODE_CONNECTED_IDLE,
                    channelId = CHANNEL_CONNECTION_ID,
                    title = title,
                    text = text,
                    bigText = bigText?.takeIf { it.isNotBlank() },
                    ongoing = true,
                )
            }
        }

        internal fun buildInterruptedOnSwipeSpec(
            completedCount: Int,
            totalCount: Int,
        ): ForegroundNotificationSpec {
            val safeTotal = totalCount.coerceAtLeast(1)
            val safeCompleted = completedCount.coerceIn(0, safeTotal)
            return buildSpec(
                mode = MODE_INTERRUPTED,
                title = "导入中断 · 已完成 $safeCompleted/$safeTotal 张",
                text = "相机 Wi-Fi 已断开，回到 App 可继续",
            )
        }

        fun ensureChannels(context: Context) {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return
            val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                ?: return

            if (nm.getNotificationChannel(CHANNEL_TRANSFER_ID) == null) {
                val transferChannel = NotificationChannel(
                    CHANNEL_TRANSFER_ID,
                    "照片传输",
                    NotificationManager.IMPORTANCE_LOW,
                ).apply {
                    description = "原片导入进度、完成提醒与热点送图状态"
                    setSound(null, null)
                    enableVibration(false)
                    setShowBadge(false)
                }
                nm.createNotificationChannel(transferChannel)
            }

            if (nm.getNotificationChannel(CHANNEL_CONNECTION_ID) == null) {
                val connChannel = NotificationChannel(
                    CHANNEL_CONNECTION_ID,
                    "相机连接",
                    NotificationManager.IMPORTANCE_MIN,
                ).apply {
                    description = "相机 Wi-Fi 连接占用提示与快捷休眠"
                    setSound(null, null)
                    enableVibration(false)
                    setShowBadge(false)
                }
                nm.createNotificationChannel(connChannel)
            }
        }

        fun buildNotification(
            context: Context,
            spec: ForegroundNotificationSpec,
        ): Notification {
            val builder = NotificationCompat.Builder(context, spec.channelId)
                .setSmallIcon(R.drawable.ic_stat_shutterdrop)
                .setColor(ACCENT_COLOR)
                .setContentTitle(spec.title)
                .setContentText(spec.text)
                .setOngoing(spec.ongoing)
                .setAutoCancel(!spec.ongoing)
                .setOnlyAlertOnce(true)
                .setSilent(true)
                .setCategory(
                    if (spec.mode == MODE_TRANSFERRING) {
                        NotificationCompat.CATEGORY_PROGRESS
                    } else {
                        NotificationCompat.CATEGORY_SERVICE
                    },
                )
                .setVisibility(NotificationCompat.VISIBILITY_PUBLIC)

            if (!spec.subText.isNullOrBlank()) {
                builder.setSubText(spec.subText)
            }
            if (!spec.bigText.isNullOrBlank()) {
                builder.setStyle(NotificationCompat.BigTextStyle().bigText(spec.bigText))
            }
            if (spec.progress != null && spec.maxProgress != null) {
                builder.setProgress(spec.maxProgress, spec.progress, false)
            }

            val bodyIntent = createLaunchActivityPendingIntent(
                context = context,
                actionId = spec.bodyActionId,
                requestCode = 3100 + spec.mode.hashCode().and(0xFF),
            )
            if (bodyIntent != null) {
                builder.setContentIntent(bodyIntent)
            }

            spec.actions.forEachIndexed { index, actionSpec ->
                val pending = if (actionSpec.opensApp) {
                    createLaunchActivityPendingIntent(
                        context = context,
                        actionId = actionSpec.actionId,
                        requestCode = 3200 + index * 31 + actionSpec.actionId.hashCode().and(0xFF),
                    )
                } else {
                    createServiceButtonPendingIntent(
                        context = context,
                        actionId = actionSpec.actionId,
                        requestCode = 3400 + index * 31 + actionSpec.actionId.hashCode().and(0xFF),
                    )
                }
                if (pending != null) {
                    builder.addAction(0, actionSpec.label, pending)
                }
            }

            return builder.build()
        }

        fun postDismissibleNotification(
            context: Context,
            spec: ForegroundNotificationSpec,
        ) {
            ensureChannels(context)
            val notification = buildNotification(context, spec)
            notifySafely(context, ALERT_NOTIFICATION_ID, notification)
        }

        fun cancelAlertNotification(context: Context) {
            try {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                nm?.cancel(ALERT_NOTIFICATION_ID)
            } catch (_: Exception) {
            }
        }

        fun updateFromPlugin(
            context: Context,
            mode: String,
            title: String,
            text: String,
            bigText: String?,
            subText: String?,
            progress: Int?,
            maxProgress: Int?,
            cameraModel: String?,
            completedCount: Int?,
            totalCount: Int?,
            autoSleep: Boolean?,
            sleepCharUuid: String?,
            sleepPayload: ByteArray?,
            stopForegroundOnAlert: Boolean = false,
            includeLocation: Boolean = false,
        ): Boolean {
            if (autoSleep != null) {
                savePersistedAutoSleep(context, autoSleep)
            }
            if (!sleepCharUuid.isNullOrBlank()) {
                sleepCharacteristicUuid = sleepCharUuid
            }
            if (sleepPayload != null && sleepPayload.isNotEmpty()) {
                sleepPayloadBytes = sleepPayload
            }
            if (!cameraModel.isNullOrBlank()) {
                activeCameraModel = cameraModel
            }
            if (completedCount != null) {
                activeCompletedCount = completedCount
            }
            if (totalCount != null) {
                activeTotalCount = totalCount
            }

            ensureChannels(context)
            val spec = buildSpec(
                mode = mode,
                title = title,
                text = text,
                bigText = bigText,
                subText = subText,
                progress = progress,
                maxProgress = maxProgress,
            )

            if (!spec.ongoing) {
                if (stopForegroundOnAlert) {
                    stopFromPlugin(context, cancelAlerts = false)
                }
                postDismissibleNotification(context, spec)
                return true
            }

            val intent = Intent(context, ShutterDropForegroundService::class.java).apply {
                putExtra(EXTRA_MODE, mode)
                putExtra(EXTRA_TITLE, title)
                putExtra(EXTRA_TEXT, text)
                if (bigText != null) putExtra(EXTRA_BIG_TEXT, bigText)
                if (subText != null) putExtra(EXTRA_SUB_TEXT, subText)
                if (progress != null) putExtra(EXTRA_PROGRESS, progress)
                if (maxProgress != null) putExtra(EXTRA_MAX_PROGRESS, maxProgress)
                if (cameraModel != null) putExtra(EXTRA_CAMERA_MODEL, cameraModel)
                if (completedCount != null) putExtra(EXTRA_COMPLETED_COUNT, completedCount)
                if (totalCount != null) putExtra(EXTRA_TOTAL_COUNT, totalCount)
                if (autoSleep != null) putExtra(EXTRA_AUTO_SLEEP_ON_CLOSE, autoSleep)
                if (sleepCharUuid != null) putExtra(EXTRA_SLEEP_CHAR_UUID, sleepCharUuid)
                if (sleepPayload != null && sleepPayload.isNotEmpty()) {
                    putExtra(EXTRA_SLEEP_PAYLOAD, sleepPayload)
                }
                if (includeLocation) {
                    putExtra(EXTRA_INCLUDE_LOCATION, true)
                }
            }

            return try {
                // Always prefer startForegroundService so Android 12+/HyperOS
                // background mode transitions (e.g. connected_idle -> transferring)
                // still enter onStartCommand and acquire WakeLock/WifiLock cleanly.
                ContextCompat.startForegroundService(context, intent)
                true
            } catch (_: Exception) {
                try {
                    if (activeMode != null) {
                        context.startService(intent)
                        return true
                    }
                } catch (_: Exception) {
                }
                // Background start restriction on Android 12+: degrade gracefully to
                // posting the status notification without throwing.
                activeMode = mode
                notifySafely(context, ONGOING_NOTIFICATION_ID, buildNotification(context, spec))
                false
            }
        }

        fun stopFromPlugin(context: Context, cancelAlerts: Boolean = false) {
            val hadActive = activeMode != null
            clearActiveState()
            if (cancelAlerts) {
                cancelAlertNotification(context)
            }
            try {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                nm?.cancel(ONGOING_NOTIFICATION_ID)
            } catch (_: Exception) {
            }
            if (!hadActive) return
            try {
                context.stopService(Intent(context, ShutterDropForegroundService::class.java))
            } catch (_: Exception) {
            }
        }

        internal fun computeForegroundServiceType(
            sdkInt: Int,
            mode: String = MODE_TRANSFERRING,
            hasConnectedDevicePermission: Boolean,
            includeLocation: Boolean = false,
            hasLocationPermission: Boolean = false,
        ): Int {
            if (sdkInt < Build.VERSION_CODES.Q) return 0
            if (sdkInt < Build.VERSION_CODES.UPSIDE_DOWN_CAKE) {
                return ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            }
            var type = 0
            if (hasConnectedDevicePermission) {
                type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE
            }
            if (includeLocation && hasLocationPermission) {
                type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION
            }
            // On Android 14/15+, avoid combining DATA_SYNC outside active transfers
            // when CONNECTED_DEVICE or LOCATION is already active, so idle camera
            // connections and all-day BLE GPS sync do not burn Android 15's 6h/24h
            // dataSync FGS quota.
            if (mode == MODE_TRANSFERRING || type == 0) {
                type = type or ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            }
            return type
        }

        internal fun resolveSafeForegroundServiceType(
            context: Context,
            mode: String = MODE_TRANSFERRING,
            includeLocation: Boolean = false,
        ): Int {
            if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return 0
            val hasChangeNet = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.CHANGE_NETWORK_STATE,
            ) == PackageManager.PERMISSION_GRANTED
            val hasBtConnect = ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.BLUETOOTH_CONNECT,
            ) == PackageManager.PERMISSION_GRANTED
            val hasLocation = includeLocation && (
                ContextCompat.checkSelfPermission(
                    context,
                    Manifest.permission.ACCESS_FINE_LOCATION,
                ) == PackageManager.PERMISSION_GRANTED ||
                    ContextCompat.checkSelfPermission(
                        context,
                        Manifest.permission.ACCESS_COARSE_LOCATION,
                    ) == PackageManager.PERMISSION_GRANTED
                )
            return computeForegroundServiceType(
                sdkInt = Build.VERSION.SDK_INT,
                mode = mode,
                hasConnectedDevicePermission = hasChangeNet || hasBtConnect,
                includeLocation = includeLocation,
                hasLocationPermission = hasLocation,
            )
        }

        private fun createLaunchActivityPendingIntent(
            context: Context,
            actionId: String?,
            requestCode: Int,
        ): PendingIntent? {
            val launchIntent = context.packageManager
                .getLaunchIntentForPackage(context.packageName)
                ?.apply {
                    addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
                    if (!actionId.isNullOrBlank()) {
                        putExtra(EXTRA_SERVICE_ACTION, actionId)
                    }
                } ?: return null
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            return PendingIntent.getActivity(context, requestCode, launchIntent, flags)
        }

        private fun createServiceButtonPendingIntent(
            context: Context,
            actionId: String,
            requestCode: Int,
        ): PendingIntent {
            val intent = Intent(context, ShutterDropForegroundService::class.java).apply {
                action = ACTION_SERVICE_BUTTON
                putExtra(EXTRA_SERVICE_ACTION, actionId)
            }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE
            return PendingIntent.getService(context, requestCode, intent, flags)
        }

        private fun notifySafely(
            context: Context,
            notificationId: Int,
            notification: Notification,
        ) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                val granted = ContextCompat.checkSelfPermission(
                    context,
                    Manifest.permission.POST_NOTIFICATIONS,
                ) == PackageManager.PERMISSION_GRANTED
                if (!granted) return
            }
            try {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager
                nm?.notify(notificationId, notification)
            } catch (_: SecurityException) {
            } catch (_: Exception) {
            }
        }
    }
}
