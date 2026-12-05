package dev.shutterdrop.native_bridge.wifi

import android.Manifest
import android.app.Activity
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.LinkProperties
import android.net.Network
import android.net.NetworkCapabilities
import android.net.NetworkRequest
import android.net.wifi.WifiInfo
import android.net.wifi.WifiNetworkSpecifier
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PatternMatcher
import android.provider.Settings
import androidx.core.content.ContextCompat
import java.net.Inet4Address
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicReference

class WifiNetworkBinder(private val context: Context) {
    companion object {
        private const val REQUEST_TIMEOUT_MS = 25_000L
        private const val LINK_PROPERTIES_WAIT_MS = 600L
        private const val EXACT_LINK_PROPERTIES_WAIT_MS = 1_200L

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

    private var activeCallback: ConnectivityManager.NetworkCallback? = null
    private var pendingAbortToken: Any? = null
    private var pendingAbort: (() -> Unit)? = null
    private var pendingLinkWaitRunnable: Runnable? = null

    fun bindToCameraWifi(ssid: String, passphrase: String, onResult: (Boolean) -> Unit) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q || ssid.isBlank()) {
            onResult(false)
            return
        }
        unbind()

        val request = try {
            val specBuilder = WifiNetworkSpecifier.Builder().setSsid(ssid)
            if (passphrase.isNotEmpty()) {
                specBuilder.setWpa2Passphrase(passphrase)
            }
            NetworkRequest.Builder()
                .addTransportType(NetworkCapabilities.TRANSPORT_WIFI)
                .removeCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                .setNetworkSpecifier(specBuilder.build())
                .build()
        } catch (_: Exception) {
            onResult(false)
            return
        }

        val completed = AtomicBoolean(false)
        val token = Any()
        fun finish(bound: Boolean) {
            if (completed.compareAndSet(false, true)) {
                cancelPendingLinkWait()
                synchronized(stateLock) {
                    if (pendingAbortToken === token) {
                        pendingAbortToken = null
                        pendingAbort = null
                    }
                }
                onResult(bound)
            }
        }

        val availableNetwork = AtomicReference<Network?>(null)

        fun tryFinishIfIpReady(linkProps: LinkProperties?) {
            if (completed.get()) return
            val ipInfo = extractLinkIpInfo(linkProps)
            if (ipInfo.gatewayIp == null && ipInfo.localIp == null) return
            finish(true)
        }

        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) {
                availableNetwork.set(network)
                connectivityManager.bindProcessToNetwork(network)
                val linkProps = connectivityManager.getLinkProperties(network)
                tryFinishIfIpReady(linkProps)
                if (completed.get()) return

                val waitRunnable = Runnable {
                    finish(true)
                }
                synchronized(stateLock) {
                    if (completed.get()) return
                    pendingLinkWaitRunnable?.let { mainHandler.removeCallbacks(it) }
                    pendingLinkWaitRunnable = waitRunnable
                    mainHandler.postDelayed(waitRunnable, EXACT_LINK_PROPERTIES_WAIT_MS)
                }
            }

            override fun onLinkPropertiesChanged(network: Network, linkProperties: LinkProperties) {
                if (availableNetwork.get() == network && !completed.get()) {
                    tryFinishIfIpReady(linkProperties)
                }
            }

            override fun onUnavailable() {
                clearActiveCallback(this)
                finish(false)
            }

            override fun onLost(network: Network) {
                val currentNet = availableNetwork.get()
                if (currentNet == null || currentNet == network) {
                    finish(false)
                }
            }
        }

        synchronized(stateLock) {
            activeCallback = callback
            pendingAbortToken = token
            pendingAbort = { finish(false) }
        }

        try {
            connectivityManager.requestNetwork(request, callback, REQUEST_TIMEOUT_MS.toInt())
        } catch (_: Exception) {
            clearActiveCallback(callback)
            finish(false)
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
        val includeLocationInfo = Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && hasLocationPermission()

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

        fun tryFinishIfReady(network: Network, linkProps: LinkProperties?, caps: NetworkCapabilities?) {
            if (completed.get()) return
            val ipInfo = extractLinkIpInfo(linkProps)
            if (ipInfo.gatewayIp == null && ipInfo.localIp == null) return
            val ssid = extractSsid(network, caps)
            if (includeLocationInfo && ssid == null) return
            finish(
                boundMap(
                    gatewayIp = ipInfo.gatewayIp,
                    localIp = ipInfo.localIp,
                    ssid = ssid,
                ),
            )
        }

        val callback = createPrefixNetworkCallback(
            includeLocationInfo = includeLocationInfo,
            onAvailableNetwork = { _, network ->
                availableNetwork.set(network)
                connectivityManager.bindProcessToNetwork(network)
                val linkProps = connectivityManager.getLinkProperties(network)
                tryFinishIfReady(network, linkProps, latestCapabilities.get())
                if (completed.get()) return@createPrefixNetworkCallback

                val waitRunnable = Runnable {
                    val latestInfo = extractLinkIpInfo(connectivityManager.getLinkProperties(network))
                    finish(
                        boundMap(
                            gatewayIp = latestInfo.gatewayIp,
                            localIp = latestInfo.localIp,
                            ssid = extractSsid(network, latestCapabilities.get()),
                        ),
                    )
                }
                synchronized(stateLock) {
                    if (completed.get()) return@createPrefixNetworkCallback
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
                clearActiveCallback(cb)
                finish(failedBindMap())
            },
            onLostNetwork = { network ->
                val currentNet = availableNetwork.get()
                if (currentNet == null || currentNet == network) {
                    finish(failedBindMap())
                }
            },
        )

        synchronized(stateLock) {
            activeCallback = callback
            pendingAbortToken = token
            pendingAbort = { finish(failedBindMap()) }
        }

        try {
            connectivityManager.requestNetwork(request, callback, REQUEST_TIMEOUT_MS.toInt())
        } catch (_: Exception) {
            clearActiveCallback(callback)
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

            for (network in candidates) {
                val caps = connectivityManager.getNetworkCapabilities(network) ?: continue
                if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI)) continue

                val ssid = extractSsid(network, caps)
                val isCameraSsid = isKnownCameraSsid(ssid)
                val hasInternet = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET)
                val isValidated = caps.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED)
                if (hasInternet && isValidated && !isCameraSsid) continue

                val ipInfo = extractLinkIpInfo(connectivityManager.getLinkProperties(network))
                val score = when {
                    isCameraSsid && !isValidated -> 5
                    isCameraSsid -> 4
                    !hasInternet && !isValidated -> 3
                    !hasInternet -> 2
                    !isValidated -> 1
                    else -> 0
                }
                if (score <= 0) continue

                val hasBetterGateway = ipInfo.gatewayIp != null && bestIpInfo.gatewayIp == null
                if (score > bestScore || (score == bestScore && hasBetterGateway)) {
                    bestScore = score
                    bestNetwork = network
                    bestIpInfo = ipInfo
                    bestSsid = ssid
                }
            }

            val target = bestNetwork ?: return failedBindMap()
            val bound = connectivityManager.bindProcessToNetwork(target)
            if (!bound) return failedBindMap()

            boundMap(
                gatewayIp = bestIpInfo.gatewayIp,
                localIp = bestIpInfo.localIp,
                ssid = bestSsid ?: extractSsid(target),
            )
        } catch (_: Exception) {
            failedBindMap()
        }
    }

    fun openWifiSettingsPanel(activity: Activity?): Boolean {
        val launcher: Context = activity ?: context
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            try {
                val panelIntent = Intent(Settings.Panel.ACTION_INTERNET_CONNECTIVITY).apply {
                    if (activity == null) {
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    }
                }
                launcher.startActivity(panelIntent)
                return true
            } catch (_: Exception) {
                // Fall back to standard Wi-Fi settings below.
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
        synchronized(stateLock) {
            abort = pendingAbort
            pendingAbort = null
            pendingAbortToken = null
            callbackToUnregister = activeCallback
            activeCallback = null
        }

        try {
            connectivityManager.bindProcessToNetwork(null)
        } catch (_: Exception) {
        }
        callbackToUnregister?.let {
            try {
                connectivityManager.unregisterNetworkCallback(it)
            } catch (_: Exception) {
            }
        }
        abort?.invoke()
    }

    private fun createPrefixNetworkCallback(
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

    private fun hasLocationPermission(): Boolean {
        return ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.ACCESS_FINE_LOCATION,
        ) == PackageManager.PERMISSION_GRANTED ||
            ContextCompat.checkSelfPermission(
                context,
                Manifest.permission.ACCESS_COARSE_LOCATION,
            ) == PackageManager.PERMISSION_GRANTED
    }

    private fun clearActiveCallback(callback: ConnectivityManager.NetworkCallback) {
        synchronized(stateLock) {
            if (activeCallback === callback) {
                activeCallback = null
            }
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
            val raw = wifiInfo.ssid ?: return null
            val cleaned = raw.removeSurrounding("\"").trim()
            if (cleaned.isEmpty() || cleaned.equals("<unknown ssid>", ignoreCase = true)) {
                null
            } else {
                cleaned
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun boundMap(
        gatewayIp: String?,
        localIp: String?,
        ssid: String?,
    ): Map<String, Any?> = mapOf(
        "bound" to true,
        "gatewayIp" to gatewayIp,
        "localIp" to localIp,
        "ssid" to ssid,
    )

    private fun failedBindMap(): Map<String, Any?> = mapOf(
        "bound" to false,
    )
}
