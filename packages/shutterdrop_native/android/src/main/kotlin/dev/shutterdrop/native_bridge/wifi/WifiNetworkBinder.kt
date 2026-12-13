package dev.shutterdrop.native_bridge.wifi

import android.Manifest
import android.app.Activity
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.content.pm.PackageManager
import android.location.LocationManager
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.MacAddress
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiInfo
import android.net.wifi.WifiManager
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PatternMatcher
import android.provider.Settings
import androidx.core.content.ContextCompat
import androidx.core.location.LocationManagerCompat
import java.net.Inet4Address
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

class WifiNetworkBinder(private val context: Context) {
    companion object {
        private const val REQUEST_TIMEOUT_MS = 30_000L
        private const val BSSID_REQUEST_TIMEOUT_MS = 18_000L
        private const val MIN_CUSTOM_TIMEOUT_MS = 3_000L
        private const val MAX_CUSTOM_TIMEOUT_MS = 60_000L
        private const val CELLULAR_REQUEST_TIMEOUT_MS = 6_000L

        internal fun resolveRequestTimeoutMs(
            hasBssid: Boolean,
            overrideTimeoutMs: Long? = null,
        ): Long {
            val fallback = if (hasBssid) BSSID_REQUEST_TIMEOUT_MS else REQUEST_TIMEOUT_MS
            val custom = overrideTimeoutMs ?: return fallback
            if (custom <= 0L) return fallback
            return custom.coerceIn(MIN_CUSTOM_TIMEOUT_MS, MAX_CUSTOM_TIMEOUT_MS)
        }
        private const val LINK_PROPERTIES_WAIT_MS = 600L
        private const val EXACT_LINK_PROPERTIES_WAIT_MS = 1_200L
        private val BSSID_REGEX = Regex("^[0-9a-fA-F]{2}(:[0-9a-fA-F]{2}){5}$")

        private val KNOWN_CAMERA_SSID_PREFIXES = listOf(
            "Z_",
            "Nikon_",
            "NIKON_",
            "DIRECT-",
            "EOS",
            "FUJIFILM-",
            "X2D",
            "Canon",
            "Hasselblad",
        )

        internal fun isKnownCameraSsid(ssid: String?): Boolean {
            val trimmed = ssid?.trim() ?: return false
            if (trimmed.isEmpty()) return false
            return KNOWN_CAMERA_SSID_PREFIXES.any { prefix ->
                trimmed.startsWith(prefix, ignoreCase = true)
            }
        }

        /**
         * Scores an already-connected Wi-Fi network as a candidate camera AP.
         * Returns `0` for regular home/office router Wi-Fi (even when
         * `isValidated == false` behind a proxy or captive portal) so the
         * app switches cleanly to the camera hotspot instead of falsely
         * binding to the user's home Wi-Fi.
         */
        internal fun scoreExistingWifiCandidate(
            ssid: String?,
            hasInternet: Boolean,
            isValidated: Boolean,
        ): Int {
            val isCameraSsid = isKnownCameraSsid(ssid)
            if (isCameraSsid) {
                return if (!isValidated) 5 else 4
            }
            if (hasInternet) {
                return 0
            }
            return if (!isValidated) 3 else 2
        }

        internal fun normalizeBssid(raw: String?): String? {
            val trimmed = raw?.trim() ?: return null
            if (trimmed.isEmpty()) return null
            val lower = trimmed.lowercase()
            if (lower == "02:00:00:00:00:00" ||
                lower == "00:00:00:00:00:00" ||
                lower == "ff:ff:ff:ff:ff:ff"
            ) {
                return null
            }
            if (!BSSID_REGEX.matches(lower)) return null
            val firstOctet = lower.substring(0, 2).toIntOrNull(16) ?: return null
            // Reject multicast / group MAC addresses (LSB of first octet set).
            if ((firstOctet and 1) != 0) return null
            return lower
        }

        internal fun isValidCameraBssid(bssid: String?): Boolean = normalizeBssid(bssid) != null

        internal fun cleanSsid(raw: String?): String? {
            if (raw == null) return null
            val cleaned = raw.removeSurrounding("\"").trim()
            return if (cleaned.isEmpty() || cleaned.equals("<unknown ssid>", ignoreCase = true)) {
                null
            } else {
                cleaned
            }
        }

        internal fun isVpnCapabilities(
            hasVpnTransport: Boolean,
            hasNotVpnCapability: Boolean,
        ): Boolean = hasVpnTransport && !hasNotVpnCapability

        internal fun <N> evaluateVpnActive(
            getActiveNetwork: () -> N?,
            getAllNetworks: () -> Array<N>,
            isVpnNetwork: (N) -> Boolean,
        ): Boolean {
            return try {
                val active = getActiveNetwork()
                if (active != null) {
                    isVpnNetwork(active)
                } else {
                    getAllNetworks().any(isVpnNetwork)
                }
            } catch (_: Exception) {
                false
            }
        }
    }

    private data class LinkIpInfo(
        val gatewayIp: String?,
        val localIp: String?,
        val isPrivateGateway: Boolean,
    )

    private val connectivityManager =
        context.getSystemService(Context.CONNECTIVITY_SERVICE) as ConnectivityManager
    private val mainHandler = Handler(Looper.getMainLooper())
    private val stateLock = Any()

    private var cameraWifiCallback: ConnectivityManager.NetworkCallback? = null
    private var cameraWifiNetwork: Network? = null
    private var pendingAbortToken: Any? = null
    private var pendingAbort: (() -> Unit)? = null
    private var pendingLinkWaitRunnable: Runnable? = null

    private var cellularCallback: ConnectivityManager.NetworkCallback? = null
    private var cellularNetwork: Network? = null
    private var pendingCellularAbortToken: Any? = null
    private var pendingCellularAbort: (() -> Unit)? = null

    private var scopedCellularCallback: ConnectivityManager.NetworkCallback? = null
    private var scopedCellularNetwork: Network? = null
    private var scopedCellularRefCount: Int = 0
    private val pendingScopedCellularWaiters = mutableListOf<(Network?) -> Unit>()

    fun isCameraWifiBound(): Boolean {
        val net = synchronized(stateLock) { cameraWifiNetwork } ?: return false
        return try {
            connectivityManager.getNetworkCapabilities(net) != null
        } catch (_: Exception) {
            false
        }
    }

    /**
     * Unbinds camera Wi-Fi and waits up to [timeoutMs] for Android's netd/HAL to finish
     * tearing down the camera Wi-Fi Specifier before starting LocalOnlyHotspot.
     */
    fun unbindAndWaitForRelease(timeoutMs: Long = 800L, onComplete: () -> Unit) {
        val previousNet = synchronized(stateLock) { cameraWifiNetwork }
        unbind()
        if (previousNet == null) {
            onComplete()
            return
        }
        val deadline = System.currentTimeMillis() + timeoutMs.coerceIn(200L, 2_000L)
        fun poll() {
            val stillAlive = try {
                connectivityManager.getNetworkCapabilities(previousNet) != null
            } catch (_: Exception) {
                false
            }
            if (!stillAlive || System.currentTimeMillis() >= deadline) {
                // Extra 200ms HAL radio settle margin to avoid ERROR_INCOMPATIBLE_MODE
                mainHandler.postDelayed({ onComplete() }, 200L)
            } else {
                mainHandler.postDelayed({ poll() }, 100L)
            }
        }
        poll()
    }

    /**
     * Acquires a cellular [Network] reference WITHOUT calling `bindProcessToNetwork`,
     * leaving camera Wi-Fi process routing untouched for PTP/IP & HTTP camera traffic.
     * Reference-counted so concurrent uploads safely share one cellular request.
     */
    fun acquireCellularNetwork(onResult: (Network?) -> Unit) {
        synchronized(stateLock) {
            scopedCellularRefCount++
            val existing = scopedCellularNetwork
            if (existing != null) {
                val stillValid = try {
                    connectivityManager.getNetworkCapabilities(existing) != null
                } catch (_: Exception) {
                    false
                }
                if (stillValid) {
                    onResult(existing)
                    return
                }
                scopedCellularNetwork = null
            }
            pendingScopedCellularWaiters.add(onResult)
            if (scopedCellularCallback != null) {
                return
            }
        }

        val request = try {
            NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .build()
        } catch (_: Exception) {
            val waiters = synchronized(stateLock) {
                val copy = pendingScopedCellularWaiters.toList()
                pendingScopedCellularWaiters.clear()
                copy
            }
            waiters.forEach { it(null) }
            return
        }

        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                val waiters = synchronized(stateLock) {
                    if (scopedCellularCallback === this) {
                        scopedCellularNetwork = network
                    }
                    val copy = pendingScopedCellularWaiters.toList()
                    pendingScopedCellularWaiters.clear()
                    copy
                }
                waiters.forEach { it(network) }
            }

            override fun onUnavailable() {
                val waiters = synchronized(stateLock) {
                    if (scopedCellularCallback === this) {
                        scopedCellularCallback = null
                        scopedCellularNetwork = null
                    }
                    val copy = pendingScopedCellularWaiters.toList()
                    pendingScopedCellularWaiters.clear()
                    copy
                }
                waiters.forEach { it(null) }
            }

            override fun onLost(network: Network) {
                synchronized(stateLock) {
                    if (scopedCellularNetwork == network) {
                        scopedCellularNetwork = null
                    }
                }
            }
        }

        synchronized(stateLock) {
            scopedCellularCallback = callback
        }
        try {
            connectivityManager.requestNetwork(
                request,
                callback,
                CELLULAR_REQUEST_TIMEOUT_MS.toInt(),
            )
        } catch (_: Exception) {
            val waiters = synchronized(stateLock) {
                if (scopedCellularCallback === callback) {
                    scopedCellularCallback = null
                    scopedCellularNetwork = null
                }
                val copy = pendingScopedCellularWaiters.toList()
                pendingScopedCellularWaiters.clear()
                copy
            }
            waiters.forEach { it(null) }
        }
    }

    fun releaseCellularNetwork() {
        val cbToRelease: ConnectivityManager.NetworkCallback?
        synchronized(stateLock) {
            if (scopedCellularRefCount > 0) {
                scopedCellularRefCount--
            }
            if (scopedCellularRefCount > 0) {
                return
            }
            cbToRelease = scopedCellularCallback
            scopedCellularCallback = null
            scopedCellularNetwork = null
        }
        cbToRelease?.let {
            try {
                connectivityManager.unregisterNetworkCallback(it)
            } catch (_: Exception) {
            }
        }
    }

    fun bindToCameraWifi(
        ssid: String,
        passphrase: String,
        bssid: String? = null,
        onResult: (Boolean) -> Unit,
    ) {
        bindToCameraWifiDetailed(ssid, passphrase, bssid) { payload ->
            onResult(payload["bound"] == true)
        }
    }

    fun bindToCameraWifiDetailed(
        ssid: String,
        passphrase: String,
        bssid: String? = null,
        timeoutMs: Long? = null,
        onResult: (Map<String, Any?>) -> Unit,
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || ssid.isBlank()) {
            onResult(failedBindMap())
            return
        }
        unbind()

        val normalizedBssid = normalizeBssid(bssid)
        val request = try {
            val specBuilder = WifiNetworkSpecifier.Builder().setSsid(ssid)
            if (passphrase.isNotEmpty()) {
                specBuilder.setWpa2Passphrase(passphrase)
            }
            if (normalizedBssid != null) {
                try {
                    specBuilder.setBssid(MacAddress.fromString(normalizedBssid))
                } catch (_: IllegalArgumentException) {
                    // Ignore malformed or restricted MAC and fall back to SSID-only binding.
                }
            }
            NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .setNetworkSpecifier(specBuilder.build())
                .build()
        } catch (_: Exception) {
            onResult(failedBindMap())
            return
        }

        val completed = AtomicBoolean(false)
        val token = Any()
        val includeLocationInfo = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            hasFineLocationPermission() &&
            isLocationServiceEnabled()
        val requestTimeoutMs = resolveRequestTimeoutMs(
            hasBssid = normalizedBssid != null,
            overrideTimeoutMs = timeoutMs,
        )

        fun finish(payload: Map<String, Any?>) {
            if (completed.compareAndSet(false, true)) {
                cancelPendingLinkWait()
                synchronized(stateLock) {
                    if (pendingAbortToken === token) {
                        pendingAbortToken = null
                        pendingAbort = null
                    }
                }
                onResult(payload)
            }
        }

        val availableNetwork = AtomicReference<Network?>(null)
        val latestCapabilities = AtomicReference<NetworkCapabilities?>(null)
        val capturedBssid = AtomicReference<String?>(null)
        val capturedSsid = AtomicReference<String?>(null)
        val capturedFrequencyMhz = AtomicReference<Int?>(null)
        val capturedLinkSpeedMbps = AtomicReference<Int?>(null)

        fun captureWifiIdentity(network: Network, capsOverride: NetworkCapabilities? = null) {
            val caps = capsOverride ?: connectivityManager.getNetworkCapabilities(network)
            extractSsid(network, caps)?.let { capturedSsid.set(it) }
            extractBssid(network, caps)?.let { capturedBssid.set(it) }
            extractWifiFrequencyMhz(network, caps)?.let { capturedFrequencyMhz.set(it) }
            extractWifiLinkSpeedMbps(network, caps)?.let { capturedLinkSpeedMbps.set(it) }
        }

        fun tryFinishIfReady(network: Network, linkProps: LinkProperties?, caps: NetworkCapabilities?) {
            if (completed.get()) return
            captureWifiIdentity(network, caps)
            val ipInfo = extractLinkIpInfo(linkProps)
            if (ipInfo.gatewayIp == null && ipInfo.localIp == null) return
            val actualSsid = capturedSsid.get()
            val actualBssid = capturedBssid.get()
            if (includeLocationInfo && actualBssid == null) return
            try {
                connectivityManager.bindProcessToNetwork(network)
            } catch (_: Exception) {
            }
            finish(
                boundMap(
                    gatewayIp = ipInfo.gatewayIp,
                    localIp = ipInfo.localIp,
                    ssid = actualSsid ?: ssid,
                    bssid = actualBssid ?: normalizedBssid,
                    frequencyMhz = capturedFrequencyMhz.get(),
                    linkSpeedMbps = capturedLinkSpeedMbps.get(),
                ),
            )
        }

        val callback = createDetailedNetworkCallback(
            includeLocationInfo = includeLocationInfo,
            onAvailableNetwork = { _, network ->
                availableNetwork.set(network)
                synchronized(stateLock) {
                    cameraWifiNetwork = network
                }
                connectivityManager.bindProcessToNetwork(network)
                captureWifiIdentity(network, latestCapabilities.get())
                val linkProps = connectivityManager.getLinkProperties(network)
                tryFinishIfReady(network, linkProps, latestCapabilities.get())
                if (completed.get()) return@createDetailedNetworkCallback

                val waitRunnable = Runnable {
                    captureWifiIdentity(network, latestCapabilities.get())
                    val latestInfo = extractLinkIpInfo(connectivityManager.getLinkProperties(network))
                    finish(
                        boundMap(
                            gatewayIp = latestInfo.gatewayIp,
                            localIp = latestInfo.localIp,
                            ssid = capturedSsid.get() ?: ssid,
                            bssid = capturedBssid.get() ?: normalizedBssid,
                            frequencyMhz = capturedFrequencyMhz.get(),
                            linkSpeedMbps = capturedLinkSpeedMbps.get(),
                        ),
                    )
                }
                synchronized(stateLock) {
                    if (completed.get()) return@createDetailedNetworkCallback
                    pendingLinkWaitRunnable?.let { mainHandler.removeCallbacks(it) }
                    pendingLinkWaitRunnable = waitRunnable
                    mainHandler.postDelayed(waitRunnable, EXACT_LINK_PROPERTIES_WAIT_MS)
                }
            },
            onLinkProps = { network, linkProperties ->
                if (availableNetwork.get() == network && !completed.get()) {
                    tryFinishIfReady(network, linkProperties, latestCapabilities.get())
                }
            },
            onCapsChanged = { network, networkCapabilities ->
                val currentNet = availableNetwork.get()
                if (currentNet == null || currentNet == network) {
                    latestCapabilities.set(networkCapabilities)
                    captureWifiIdentity(network, networkCapabilities)
                }
                if (availableNetwork.get() == network && !completed.get()) {
                    tryFinishIfReady(
                        network,
                        connectivityManager.getLinkProperties(network),
                        networkCapabilities,
                    )
                }
            },
            onUnavailableNetwork = { cb ->
                clearCameraWifiCallback(cb)
                finish(failedBindMap())
            },
            onLostNetwork = { network ->
                val wasBoundCamera = clearCameraWifiNetworkIfMatches(network)
                if (wasBoundCamera) {
                    rebindAfterCameraLoss()
                }
                val currentNet = availableNetwork.get()
                if (currentNet == null || currentNet == network) {
                    finish(failedBindMap())
                }
            },
        )

        synchronized(stateLock) {
            cameraWifiCallback = callback
            pendingAbortToken = token
            pendingAbort = { finish(failedBindMap()) }
        }

        try {
            connectivityManager.requestNetwork(request, callback, requestTimeoutMs.toInt())
        } catch (_: Exception) {
            clearCameraWifiCallback(callback)
            finish(failedBindMap())
        }
    }

    fun bindToCameraWifiByPrefix(
        ssidPrefix: String,
        passphrase: String,
        onResult: (Map<String, Any?>) -> Unit,
    ) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || ssidPrefix.isBlank()) {
            onResult(failedBindMap())
            return
        }
        unbind()

        val request = try {
            val specBuilder = WifiNetworkSpecifier.Builder()
                .setSsidPattern(PatternMatcher(ssidPrefix, PatternMatcher.PATTERN_PREFIX))
            if (passphrase.isNotEmpty()) {
                specBuilder.setWpa2Passphrase(passphrase)
            }
            NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .setNetworkSpecifier(specBuilder.build())
                .build()
        } catch (_: Exception) {
            onResult(failedBindMap())
            return
        }

        val completed = AtomicBoolean(false)
        val token = Any()
        val includeLocationInfo = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
            hasFineLocationPermission() &&
            isLocationServiceEnabled()

        fun finish(payload: Map<String, Any?>) {
            if (completed.compareAndSet(false, true)) {
                cancelPendingLinkWait()
                synchronized(stateLock) {
                    if (pendingAbortToken === token) {
                        pendingAbortToken = null
                        pendingAbort = null
                    }
                }
                onResult(payload)
            }
        }

        val availableNetwork = AtomicReference<Network?>(null)
        val latestCapabilities = AtomicReference<NetworkCapabilities?>(null)
        val capturedSsid = AtomicReference<String?>(null)
        val capturedBssid = AtomicReference<String?>(null)
        val capturedFrequencyMhz = AtomicReference<Int?>(null)
        val capturedLinkSpeedMbps = AtomicReference<Int?>(null)

        fun captureWifiIdentity(network: Network, capsOverride: NetworkCapabilities? = null) {
            val caps = capsOverride ?: connectivityManager.getNetworkCapabilities(network)
            extractSsid(network, caps)?.let { capturedSsid.set(it) }
            extractBssid(network, caps)?.let { capturedBssid.set(it) }
            extractWifiFrequencyMhz(network, caps)?.let { capturedFrequencyMhz.set(it) }
            extractWifiLinkSpeedMbps(network, caps)?.let { capturedLinkSpeedMbps.set(it) }
        }

        fun tryFinishIfReady(network: Network, linkProps: LinkProperties?, caps: NetworkCapabilities?) {
            if (completed.get()) return
            captureWifiIdentity(network, caps)
            val ipInfo = extractLinkIpInfo(linkProps)
            if (ipInfo.gatewayIp == null && ipInfo.localIp == null) return
            val ssid = capturedSsid.get()
            val bssid = capturedBssid.get()
            if (includeLocationInfo && (ssid == null || bssid == null)) return
            finish(
                boundMap(
                    gatewayIp = ipInfo.gatewayIp,
                    localIp = ipInfo.localIp,
                    ssid = ssid,
                    bssid = bssid,
                    frequencyMhz = capturedFrequencyMhz.get(),
                    linkSpeedMbps = capturedLinkSpeedMbps.get(),
                ),
            )
        }

        val callback = createDetailedNetworkCallback(
            includeLocationInfo = includeLocationInfo,
            onAvailableNetwork = { _, network ->
                availableNetwork.set(network)
                synchronized(stateLock) {
                    cameraWifiNetwork = network
                }
                connectivityManager.bindProcessToNetwork(network)
                captureWifiIdentity(network, latestCapabilities.get())
                val linkProps = connectivityManager.getLinkProperties(network)
                tryFinishIfReady(network, linkProps, latestCapabilities.get())
                if (completed.get()) return@createDetailedNetworkCallback

                val waitRunnable = Runnable {
                    captureWifiIdentity(network, latestCapabilities.get())
                    val latestInfo = extractLinkIpInfo(connectivityManager.getLinkProperties(network))
                    finish(
                        boundMap(
                            gatewayIp = latestInfo.gatewayIp,
                            localIp = latestInfo.localIp,
                            ssid = capturedSsid.get(),
                            bssid = capturedBssid.get(),
                            frequencyMhz = capturedFrequencyMhz.get(),
                            linkSpeedMbps = capturedLinkSpeedMbps.get(),
                        ),
                    )
                }
                synchronized(stateLock) {
                    if (completed.get()) return@createDetailedNetworkCallback
                    pendingLinkWaitRunnable?.let { mainHandler.removeCallbacks(it) }
                    pendingLinkWaitRunnable = waitRunnable
                    mainHandler.postDelayed(waitRunnable, LINK_PROPERTIES_WAIT_MS)
                }
            },
            onLinkProps = { network, linkProperties ->
                if (availableNetwork.get() == network && !completed.get()) {
                    tryFinishIfReady(network, linkProperties, latestCapabilities.get())
                }
            },
            onCapsChanged = { network, networkCapabilities ->
                val currentNet = availableNetwork.get()
                if (currentNet == null || currentNet == network) {
                    latestCapabilities.set(networkCapabilities)
                    captureWifiIdentity(network, networkCapabilities)
                }
                if (availableNetwork.get() == network && !completed.get()) {
                    tryFinishIfReady(
                        network,
                        connectivityManager.getLinkProperties(network),
                        networkCapabilities,
                    )
                }
            },
            onUnavailableNetwork = { cb ->
                clearCameraWifiCallback(cb)
                finish(failedBindMap())
            },
            onLostNetwork = { network ->
                val wasBoundCamera = clearCameraWifiNetworkIfMatches(network)
                if (wasBoundCamera) {
                    rebindAfterCameraLoss()
                }
                val currentNet = availableNetwork.get()
                if (currentNet == null || currentNet == network) {
                    finish(failedBindMap())
                }
            },
        )

        synchronized(stateLock) {
            cameraWifiCallback = callback
            pendingAbortToken = token
            pendingAbort = { finish(failedBindMap()) }
        }

        try {
            connectivityManager.requestNetwork(request, callback, REQUEST_TIMEOUT_MS.toInt())
        } catch (_: Exception) {
            clearCameraWifiCallback(callback)
            finish(failedBindMap())
        }
    }

    fun bindToCurrentCameraWifi(): Map<String, Any?> {
        return try {
            @Suppress("DEPRECATION")
            val candidates = connectivityManager.allNetworks.toMutableList()
            connectivityManager.activeNetwork?.let { active ->
                if (!candidates.contains(active)) {
                    candidates.add(active)
                }
            }

            var bestNetwork: Network? = null
            var bestScore = 0
            var bestIpInfo = LinkIpInfo(gatewayIp = null, localIp = null, isPrivateGateway = false)
            var bestSsid: String? = null
            var bestBssid: String? = null

            for (network in candidates) {
                val caps = connectivityManager.getNetworkCapabilities(network) ?: continue
                if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) continue

                val ssid = extractSsid(network, caps)
                val bssid = extractBssid(network, caps)
                val hasInternet = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                val isValidated = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                val score = scoreExistingWifiCandidate(
                    ssid = ssid,
                    hasInternet = hasInternet,
                    isValidated = isValidated,
                )
                if (score <= 0) continue

                val ipInfo = extractLinkIpInfo(connectivityManager.getLinkProperties(network))

                val hasBetterGateway = ipInfo.gatewayIp != null && bestIpInfo.gatewayIp == null
                if (score > bestScore || (score == bestScore && hasBetterGateway)) {
                    bestScore = score
                    bestNetwork = network
                    bestIpInfo = ipInfo
                    bestSsid = ssid
                    bestBssid = bssid
                }
            }

            val target = bestNetwork ?: return failedBindMap()
            val previousCallback: ConnectivityManager.NetworkCallback?
            synchronized(stateLock) {
                previousCallback = cameraWifiCallback
                cameraWifiCallback = null
            }
            previousCallback?.let {
                try {
                    connectivityManager.unregisterNetworkCallback(it)
                } catch (_: Exception) {
                }
            }

            val bound = connectivityManager.bindProcessToNetwork(target)
            if (!bound) return failedBindMap()

            // Passively monitor the bound camera Wi-Fi via registerNetworkCallback
            // (never requestNetwork without a WifiNetworkSpecifier, which can
            // trigger Android/HyperOS Wi-Fi re-selection and drop a manually
            // joined camera AP).
            val monitorCallback = object : ConnectivityManager.NetworkCallback() {
                override fun onLost(network: Network) {
                    val wasBoundCamera = clearCameraWifiNetworkIfMatches(network)
                    if (wasBoundCamera) {
                        rebindAfterCameraLoss()
                    }
                }
            }
            synchronized(stateLock) {
                cameraWifiNetwork = target
                cameraWifiCallback = monitorCallback
            }
            try {
                val monitorRequest = NetworkRequest.Builder()
                    .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                    .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                    .build()
                connectivityManager.registerNetworkCallback(monitorRequest, monitorCallback)
            } catch (_: Exception) {
                clearCameraWifiCallback(monitorCallback)
            }

            val targetCaps = connectivityManager.getNetworkCapabilities(target)
            val resolvedSsid = bestSsid ?: extractSsid(target, targetCaps)
            val resolvedBssid = bestBssid
                ?: extractBssid(target, targetCaps)
                ?: fallbackCurrentWifiBssid(resolvedSsid)
            val frequencyMhz = extractWifiFrequencyMhz(target, targetCaps)
            val linkSpeedMbps = extractWifiLinkSpeedMbps(target, targetCaps)

            boundMap(
                gatewayIp = bestIpInfo.gatewayIp,
                localIp = bestIpInfo.localIp,
                ssid = resolvedSsid,
                bssid = resolvedBssid,
                frequencyMhz = frequencyMhz,
                linkSpeedMbps = linkSpeedMbps,
            )
        } catch (_: Exception) {
            failedBindMap()
        }
    }

    fun isVpnActive(): Boolean {
        @Suppress("DEPRECATION")
        return evaluateVpnActive(
            getActiveNetwork = { connectivityManager.activeNetwork },
            getAllNetworks = { connectivityManager.allNetworks },
            isVpnNetwork = { network ->
                val caps = connectivityManager.getNetworkCapabilities(network)
                    ?: return@evaluateVpnActive false
                isVpnCapabilities(
                    hasVpnTransport = caps.hasTransport(NetworkCapabilities.TRANSPORT_VPN),
                    hasNotVpnCapability = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_NOT_VPN),
                )
            },
        )
    }

    fun openVpnSettings(activity: Activity?): Boolean {
        val launcher: Context = activity ?: context
        val actions = listOf(
            Settings.ACTION_VPN_SETTINGS,
            Settings.ACTION_WIRELESS_SETTINGS,
        )
        for (action in actions) {
            try {
                val intent = Intent(action).apply {
                    if (activity == null) {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                }
                launcher.startActivity(intent)
                return true
            } catch (_: Exception) {
                // Fall back to next settings destination.
            }
        }
        return false
    }

    fun bindToCellularInternet(onResult: (Boolean) -> Unit) {
        unbindCellularInternet()

        val request = try {
            NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_CELLULAR)
                .addCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .build()
        } catch (_: Exception) {
            onResult(false)
            return
        }

        val completed = AtomicBoolean(false)
        val token = Any()
        fun finish(bound: Boolean) {
            if (completed.compareAndSet(false, true)) {
                synchronized(stateLock) {
                    if (pendingCellularAbortToken === token) {
                        pendingCellularAbortToken = null
                        pendingCellularAbort = null
                    }
                }
                onResult(bound)
            }
        }

        val availableNetwork = AtomicReference<Network?>(null)

        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                availableNetwork.set(network)
                val bound = try {
                    connectivityManager.bindProcessToNetwork(network)
                } catch (_: Exception) {
                    false
                }
                if (bound) {
                    synchronized(stateLock) {
                        if (cellularCallback === this) {
                            cellularNetwork = network
                        }
                    }
                } else {
                    clearCellularCallback(this)
                    try {
                        connectivityManager.unregisterNetworkCallback(this)
                    } catch (_: Exception) {
                    }
                }
                finish(bound)
            }

            override fun onUnavailable() {
                clearCellularCallback(this)
                finish(false)
            }

            override fun onLost(network: Network) {
                val wasBoundCellular = clearCellularNetworkIfMatches(network)
                if (wasBoundCellular) {
                    rebindAfterCellularLoss()
                }
                val currentNet = availableNetwork.get()
                if (currentNet == null || currentNet == network) {
                    finish(false)
                }
            }
        }

        synchronized(stateLock) {
            cellularCallback = callback
            pendingCellularAbortToken = token
            pendingCellularAbort = { finish(false) }
        }

        try {
            connectivityManager.requestNetwork(
                request,
                callback,
                CELLULAR_REQUEST_TIMEOUT_MS.toInt(),
            )
        } catch (_: Exception) {
            clearCellularCallback(callback)
            finish(false)
        }
    }

    fun unbindCellularInternet() {
        val abort: (() -> Unit)?
        val callbackToUnregister: ConnectivityManager.NetworkCallback?
        val existingCameraNetwork: Network?
        synchronized(stateLock) {
            abort = pendingCellularAbort
            pendingCellularAbort = null
            pendingCellularAbortToken = null
            callbackToUnregister = cellularCallback
            cellularCallback = null
            cellularNetwork = null
            existingCameraNetwork = cameraWifiNetwork
        }

        callbackToUnregister?.let {
            try {
                connectivityManager.unregisterNetworkCallback(it)
            } catch (_: Exception) {
            }
        }

        val cameraStillValid = existingCameraNetwork != null && try {
            connectivityManager.getNetworkCapabilities(existingCameraNetwork) != null
        } catch (_: Exception) {
            false
        }

        if (cameraStillValid) {
            try {
                connectivityManager.bindProcessToNetwork(existingCameraNetwork)
            } catch (_: Exception) {
                try {
                    connectivityManager.bindProcessToNetwork(null)
                } catch (_: Exception) {
                }
            }
        } else {
            if (existingCameraNetwork != null) {
                clearCameraWifiNetworkIfMatches(existingCameraNetwork)
            }
            try {
                connectivityManager.bindProcessToNetwork(null)
            } catch (_: Exception) {
            }
        }
        abort?.invoke()
    }

    fun isWifiEnabled(): Boolean {
        return try {
            val wm = context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            wm?.isWifiEnabled ?: true
        } catch (_: Exception) {
            true
        }
    }

    /**
     * Ensures phone Wi-Fi radio is enabled before attempting to switch to the
     * camera hotspot. On Android < 10 enables Wi-Fi programmatically; on
     * Android 10+ launches the floating `Settings.Panel.ACTION_WIFI` toggle
     * sheet over the app and waits seamlessly until Wi-Fi turns ON (or is
     * cancelled / times out).
     */
    fun ensureWifiEnabled(
        activity: Activity?,
        timeoutMs: Long = 25_000L,
        onResult: (Boolean) -> Unit,
    ) {
        if (isWifiEnabled()) {
            onResult(true)
            return
        }

        val completed = AtomicBoolean(false)
        val token = Any()
        val receiverRef = AtomicReference<BroadcastReceiver?>(null)
        val pollRef = AtomicReference<Runnable?>(null)
        val timeoutRef = AtomicReference<Runnable?>(null)
        val settleRef = AtomicReference<Runnable?>(null)
        val appContext = context.applicationContext

        fun finish(enabled: Boolean) {
            if (!completed.compareAndSet(false, true)) return
            pollRef.getAndSet(null)?.let { mainHandler.removeCallbacks(it) }
            timeoutRef.getAndSet(null)?.let { mainHandler.removeCallbacks(it) }
            settleRef.getAndSet(null)?.let { mainHandler.removeCallbacks(it) }
            receiverRef.getAndSet(null)?.let { receiver ->
                try {
                    appContext.unregisterReceiver(receiver)
                } catch (_: Exception) {
                }
            }
            synchronized(stateLock) {
                if (pendingAbortToken === token) {
                    pendingAbortToken = null
                    pendingAbort = null
                }
            }
            onResult(enabled)
        }

        fun scheduleEnabledFinish() {
            if (completed.get() || settleRef.get() != null) return
            val settle = Runnable { finish(true) }
            if (settleRef.compareAndSet(null, settle)) {
                // Brief settle so Android WifiService finishes radio bring-up
                // before requestNetwork(WifiNetworkSpecifier) starts scanning.
                mainHandler.postDelayed(settle, 600L)
            }
        }

        synchronized(stateLock) {
            pendingAbort?.invoke()
            pendingAbortToken = token
            pendingAbort = { finish(false) }
        }

        val receiver = object : BroadcastReceiver() {
            override fun onReceive(ctx: Context?, intent: Intent?) {
                val state = intent?.getIntExtra(
                    WifiManager.EXTRA_WIFI_STATE,
                    WifiManager.WIFI_STATE_UNKNOWN,
                )
                if (state == WifiManager.WIFI_STATE_ENABLED || isWifiEnabled()) {
                    scheduleEnabledFinish()
                }
            }
        }
        receiverRef.set(receiver)
        try {
            ContextCompat.registerReceiver(
                appContext,
                receiver,
                IntentFilter(WifiManager.WIFI_STATE_CHANGED_ACTION),
                ContextCompat.RECEIVER_EXPORTED,
            )
        } catch (_: Exception) {
            receiverRef.set(null)
        }

        val pollRunnable = object : Runnable {
            override fun run() {
                if (completed.get()) return
                if (isWifiEnabled()) {
                    scheduleEnabledFinish()
                } else {
                    mainHandler.postDelayed(this, 450L)
                }
            }
        }
        pollRef.set(pollRunnable)
        mainHandler.postDelayed(pollRunnable, 450L)

        val effectiveTimeout = timeoutMs.coerceIn(MIN_CUSTOM_TIMEOUT_MS, MAX_CUSTOM_TIMEOUT_MS)
        val timeoutRunnable = Runnable { finish(isWifiEnabled()) }
        timeoutRef.set(timeoutRunnable)
        mainHandler.postDelayed(timeoutRunnable, effectiveTimeout)

        var triggered = false
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            try {
                val wm = appContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                @Suppress("DEPRECATION")
                triggered = wm?.setWifiEnabled(true) == true
            } catch (_: Exception) {
            }
        }
        if (!triggered) {
            triggered = openWifiSettingsPanel(activity)
        }
        if (!triggered && !isWifiEnabled()) {
            finish(false)
        }
    }

    fun openWifiSettingsPanel(activity: Activity?): Boolean {
        val launcher: Context = activity ?: context
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val panelActions = listOf(
                Settings.Panel.ACTION_WIFI,
                Settings.Panel.ACTION_INTERNET_CONNECTIVITY,
            )
            for (action in panelActions) {
                try {
                    val panelIntent = Intent(action).apply {
                        if (activity == null) {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                    }
                    launcher.startActivity(panelIntent)
                    return true
                } catch (_: Exception) {
                    // Try next Android Settings Panel action.
                }
            }
        }
        return try {
            val wifiIntent = Intent(Settings.ACTION_WIFI_SETTINGS).apply {
                if (activity == null) {
                    addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                }
            }
            launcher.startActivity(wifiIntent)
            true
        } catch (_: Exception) {
            false
        }
    }

    fun cancelPendingBind() {
        unbind()
    }

    fun unbind() {
        cancelPendingLinkWait()
        val abort: (() -> Unit)?
        val callbackToUnregister: ConnectivityManager.NetworkCallback?
        val activeCellular: Network?
        synchronized(stateLock) {
            abort = pendingAbort
            pendingAbort = null
            pendingAbortToken = null
            callbackToUnregister = cameraWifiCallback
            cameraWifiCallback = null
            cameraWifiNetwork = null
            activeCellular = cellularNetwork
        }

        val cellularStillValid = isNetworkValid(activeCellular)
        if (cellularStillValid) {
            try {
                connectivityManager.bindProcessToNetwork(activeCellular)
            } catch (_: Exception) {
                try {
                    connectivityManager.bindProcessToNetwork(null)
                } catch (_: Exception) {
                }
            }
        } else {
            if (activeCellular != null) {
                clearCellularNetworkIfMatches(activeCellular)
            }
            try {
                connectivityManager.bindProcessToNetwork(null)
            } catch (_: Exception) {
            }
        }
        callbackToUnregister?.let {
            try {
                connectivityManager.unregisterNetworkCallback(it)
            } catch (_: Exception) {
            }
        }
        abort?.invoke()
    }

    private fun createDetailedNetworkCallback(
        includeLocationInfo: Boolean,
        onAvailableNetwork: (ConnectivityManager.NetworkCallback, Network) -> Unit,
        onLinkProps: (Network, LinkProperties) -> Unit,
        onCapsChanged: (Network, NetworkCapabilities) -> Unit,
        onUnavailableNetwork: (ConnectivityManager.NetworkCallback) -> Unit,
        onLostNetwork: (Network) -> Unit,
    ): ConnectivityManager.NetworkCallback {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && includeLocationInfo) {
            object : ConnectivityManager.NetworkCallback(
                ConnectivityManager.NetworkCallback.FLAG_INCLUDE_LOCATION_INFO,
            ) {
                override fun onAvailable(network: Network) = onAvailableNetwork(this, network)

                override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) =
                    onLinkProps(network, linkProperties)

                override fun onCapabilitiesChanged(
                    network: Network,
                    networkCapabilities: NetworkCapabilities,
                ) = onCapsChanged(network, networkCapabilities)

                override fun onUnavailable() = onUnavailableNetwork(this)

                override fun onLost(network: Network) = onLostNetwork(network)
            }
        } else {
            object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) = onAvailableNetwork(this, network)

                override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) =
                    onLinkProps(network, linkProperties)

                override fun onCapabilitiesChanged(
                    network: Network,
                    networkCapabilities: NetworkCapabilities,
                ) = onCapsChanged(network, networkCapabilities)

                override fun onUnavailable() = onUnavailableNetwork(this)

                override fun onLost(network: Network) = onLostNetwork(network)
            }
        }
    }

    private fun hasFineLocationPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.ACCESS_FINE_LOCATION,
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun isLocationServiceEnabled(): Boolean {
        val lm = context.getSystemService(Context.LOCATION_SERVICE) as? LocationManager ?: return false
        return try {
            LocationManagerCompat.isLocationEnabled(lm)
        } catch (_: Exception) {
            false
        }
    }

    private fun isNetworkValid(network: Network?): Boolean {
        if (network == null) return false
        return try {
            connectivityManager.getNetworkCapabilities(network) != null
        } catch (_: Exception) {
            false
        }
    }

    private fun rebindAfterCameraLoss() {
        val activeCellular = synchronized(stateLock) { cellularNetwork }
        if (isNetworkValid(activeCellular)) {
            try {
                connectivityManager.bindProcessToNetwork(activeCellular)
                return
            } catch (_: Exception) {
            }
        } else if (activeCellular != null) {
            clearCellularNetworkIfMatches(activeCellular)
        }
        try {
            connectivityManager.bindProcessToNetwork(null)
        } catch (_: Exception) {
        }
    }

    private fun rebindAfterCellularLoss() {
        val activeCamera = synchronized(stateLock) { cameraWifiNetwork }
        if (isNetworkValid(activeCamera)) {
            try {
                connectivityManager.bindProcessToNetwork(activeCamera)
                return
            } catch (_: Exception) {
            }
        } else if (activeCamera != null) {
            clearCameraWifiNetworkIfMatches(activeCamera)
        }
        try {
            connectivityManager.bindProcessToNetwork(null)
        } catch (_: Exception) {
        }
    }

    private fun clearCameraWifiCallback(callback: ConnectivityManager.NetworkCallback) {
        synchronized(stateLock) {
            if (cameraWifiCallback === callback) {
                cameraWifiCallback = null
            }
        }
    }

    private fun clearCameraWifiNetworkIfMatches(network: Network): Boolean {
        synchronized(stateLock) {
            if (cameraWifiNetwork == network) {
                cameraWifiNetwork = null
                return true
            }
            return false
        }
    }

    private fun clearCellularCallback(callback: ConnectivityManager.NetworkCallback) {
        synchronized(stateLock) {
            if (cellularCallback === callback) {
                cellularCallback = null
            }
        }
    }

    private fun clearCellularNetworkIfMatches(network: Network): Boolean {
        synchronized(stateLock) {
            if (cellularNetwork == network) {
                cellularNetwork = null
                return true
            }
            return false
        }
    }

    private fun cancelPendingLinkWait() {
        val runnable = synchronized(stateLock) {
            val current = pendingLinkWaitRunnable
            pendingLinkWaitRunnable = null
            current
        }
        if (runnable != null) {
            mainHandler.removeCallbacks(runnable)
        }
    }

    private fun extractLinkIpInfo(linkProperties: LinkProperties?): LinkIpInfo {
        if (linkProperties == null) {
            return LinkIpInfo(gatewayIp = null, localIp = null, isPrivateGateway = false)
        }
        val gatewayAddr = linkProperties.routes
            .firstOrNull { route ->
                val gw = route.gateway
                route.isDefaultRoute && gw is Inet4Address && !gw.isAnyLocalAddress
            }?.gateway as? Inet4Address
            ?: linkProperties.routes
                .firstOrNull { route ->
                    val gw = route.gateway
                    gw is Inet4Address && !gw.isAnyLocalAddress
                }?.gateway as? Inet4Address

        val localAddr = linkProperties.linkAddresses
            .firstOrNull { linkAddr ->
                val addr = linkAddr.address
                addr is Inet4Address && !addr.isLoopbackAddress
            }?.address as? Inet4Address

        return LinkIpInfo(
            gatewayIp = gatewayAddr?.hostAddress,
            localIp = localAddr?.hostAddress,
            isPrivateGateway = gatewayAddr?.isSiteLocalAddress == true,
        )
    }

    private fun extractSsid(network: Network, capsOverride: NetworkCapabilities? = null): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        return try {
            val caps = capsOverride ?: connectivityManager.getNetworkCapabilities(network) ?: return null
            val wifiInfo = caps.transportInfo as? WifiInfo ?: return null
            cleanSsid(wifiInfo.ssid)
        } catch (_: Exception) {
            null
        }
    }

    private fun extractBssid(network: Network, capsOverride: NetworkCapabilities? = null): String? {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return null
        return try {
            val caps = capsOverride ?: connectivityManager.getNetworkCapabilities(network) ?: return null
            val wifiInfo = caps.transportInfo as? WifiInfo ?: return null
            normalizeBssid(wifiInfo.bssid)
        } catch (_: Exception) {
            null
        }
    }

    @Suppress("DEPRECATION")
    private fun fallbackCurrentWifiBssid(expectedSsid: String?): String? {
        if (!hasFineLocationPermission() || !isLocationServiceEnabled()) return null
        return try {
            val wifiManager =
                context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
                    ?: return null
            val info = wifiManager.connectionInfo ?: return null
            val infoSsid = cleanSsid(info.ssid)
            if (expectedSsid != null && infoSsid != null && infoSsid != expectedSsid) {
                return null
            }
            normalizeBssid(info.bssid)
        } catch (_: Exception) {
            null
        }
    }

    private fun extractWifiFrequencyMhz(
        network: Network,
        capsOverride: NetworkCapabilities? = null,
    ): Int? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                val caps = capsOverride ?: connectivityManager.getNetworkCapabilities(network)
                val wifiInfo = caps?.transportInfo as? WifiInfo
                val freq = wifiInfo?.frequency ?: 0
                if (freq > 0) return freq
            } catch (_: Exception) {
            }
        }
        @Suppress("DEPRECATION")
        return try {
            val wifiManager =
                context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            val freq = wifiManager?.connectionInfo?.frequency ?: 0
            if (freq > 0) freq else null
        } catch (_: Exception) {
            null
        }
    }

    private fun extractWifiLinkSpeedMbps(
        network: Network,
        capsOverride: NetworkCapabilities? = null,
    ): Int? {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                val caps = capsOverride ?: connectivityManager.getNetworkCapabilities(network)
                val wifiInfo = caps?.transportInfo as? WifiInfo
                val speed = wifiInfo?.linkSpeed ?: 0
                if (speed > 0) return speed
            } catch (_: Exception) {
            }
        }
        @Suppress("DEPRECATION")
        return try {
            val wifiManager =
                context.applicationContext.getSystemService(Context.WIFI_SERVICE) as? WifiManager
            val speed = wifiManager?.connectionInfo?.linkSpeed ?: 0
            if (speed > 0) speed else null
        } catch (_: Exception) {
            null
        }
    }

    private fun boundMap(
        gatewayIp: String?,
        localIp: String?,
        ssid: String?,
        bssid: String? = null,
        frequencyMhz: Int? = null,
        linkSpeedMbps: Int? = null,
    ): Map<String, Any?> = mapOf(
        "bound" to true,
        "gatewayIp" to gatewayIp,
        "localIp" to localIp,
        "ssid" to ssid,
        "bssid" to bssid,
        "frequencyMhz" to frequencyMhz,
        "linkSpeedMbps" to linkSpeedMbps,
    )

    private fun failedBindMap(): Map<String, Any?> = mapOf(
        "bound" to false,
    )
}
